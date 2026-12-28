#!/usr/bin/env bash
#
# Installs every language's linters, then runs each test suite, carrying on past failures. Exits 1
# if any suite failed. CI and the repo's pre-commit config both run this.
#
# Usage: tests/all.sh [-c|--coverage]
#   -c, --coverage  also measure line coverage: Bash with bashcov (gem install --no-lock --file
#                   tests/coverage/Gemfile), Python with coverage.py (installed as needed). Prints
#                   each language's total, with HTML reports in coverage/ (Bash) and
#                   coverage/python/, Cobertura XML in each as coverage.xml, and the totals in
#                   coverage/totals.txt.

cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 2

# Git sets these for hooks, e.g. GIT_INDEX_FILE to a temporary index for `git commit -- <path>`.
# Left set, git commands in the suites' throwaway repos would use this repo's index instead,
# adding objects to it that this repo doesn't have.
unset GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE

case ${1:-} in
  '') ;;
  -c | --coverage)
    if ! command -v bashcov >/dev/null; then
      echo 'tests/all.sh: bashcov not found; run: gem install --no-lock --file tests/coverage/Gemfile' >&2
      exit 2
    fi
    venv="${LINT_CACHE:-${RUNNER_TOOL_CACHE:-${XDG_CACHE_HOME:-${HOME}/.cache}}/composite-lint}/coverage-venv"
    python="${venv}/bin/python"
    readonly venv python
    if [[ ! -x ${python} ]] && ! python3 -m venv "${venv}"; then
      exit 2
    fi
    "${python}" -m pip install -q --disable-pip-version-check -r tests/coverage/requirements.txt || exit 2

    # SimpleCov would merge a recent earlier run's results into these
    rm -rf coverage .coverage
    # This script again, without the flag: bashcov traces it and every Bash script it runs (reporting
    # per .simplecov), and TEST_COVERAGE_PYTHON runs the Python suite under coverage.py
    # bashcov warns about each traced script that's gone by its report, which the suites' temporary
    # ones (e.g. tag_release's gh stub) and sourced process substitutions always are. Only that
    # warning is dropped, so others, like deprecations, still show. Only stderr goes through the
    # filter (via fd 3, stdout bypasses it).
    {
      TEST_COVERAGE_PYTHON="${python}" bashcov --bash-path "${BASH}" --root . -- tests/all.sh 2>&1 1>&3 3>&- |
        grep -v --line-buffered '^bashcov: warning: .* was executed but has been deleted since then' >&2
      status="${PIPESTATUS[0]}"
    } 3>&1

    echo '== coverage'
    bash_total="$(jq -r '.total.lines.percent * 10 | round / 10' coverage/coverage.json)" || status=1
    python_total="$("${python}" -m coverage report --format=total --precision=1)" || status=1
    "${python}" -m coverage html -q -d coverage/python || status=1
    "${python}" -m coverage xml -q -o coverage/python/coverage.xml || status=1
    readonly bash_total python_total
    echo "Bash: ${bash_total}% (coverage/index.html)"
    echo "Python: ${python_total}% (coverage/python/index.html)"
    # only complete totals, so CI never reports half of them
    if [[ -n ${bash_total} && -n ${python_total} ]]; then
      printf 'bash=%s\npython=%s\n' "${bash_total}" "${python_total}" >coverage/totals.txt
    fi
    exit "${status}"
    ;;
  *)
    echo 'usage: tests/all.sh [-c|--coverage]' >&2
    exit 2
    ;;
esac

failed=()

suite() {
  local -r command=("${@}")
  echo "== ${command[*]}"
  "${command[@]}" || failed+=("${command[*]}")
}

# the fixtures need every language's tools, so it installs for the whole repo
suite bin/lint.sh install
suite tests/run.sh
suite tests/tag_release.sh
# Set by --coverage: a Python with coverage.py, to run this suite under
if [[ -n ${TEST_COVERAGE_PYTHON:-} ]]; then
  suite "${TEST_COVERAGE_PYTHON}" -m coverage run --source=.github/scripts tests/bump_tool_versions.py
else
  suite tests/bump_tool_versions.py
fi

if ((${#failed[@]})); then
  printf 'FAILED: %s\n' "${failed[@]}"
  exit 1
fi
