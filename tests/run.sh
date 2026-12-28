#!/usr/bin/env bash
#
# Runs bin/lint.sh against the fixtures:
#   tests/pass/            everything is detected and lints clean
#   tests/fail/<lang>/<case>/  linting <lang> fails, with output matching the regex in <case>/expect
#
# Expects the tools to be installed already (bin/lint.sh install, as tests/all.sh does).

set -o pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 2
lint=bin/lint.sh
readonly lint
failures=0

# plain output so expectations don't depend on CI annotation formats
unset GITHUB_ACTIONS
# this repo's .composite-lint.yml excludes tests/fail, which is exactly what these lint
export LINT_CONFIG_FILE=/dev/null
# and its .pre-commit-config.yaml would be found instead of the bundled config being tested
export LINT_PRE_COMMIT_CONFIG=configs/pre-commit.yaml

# Fixtures created here rather than committed, though still linted, being untracked but not
# ignored: the runner can't download an action whose repo contains a broken symlink, and OpenSSF
# Scorecard counts an unpinned image in a committed Dockerfile against the repo.
broken_symlink=tests/fail/pre-commit/broken-symlink/link
unpinned_image=tests/fail/docker/dl3006/Dockerfile
# A separate repo, for its own linter configs
here="${PWD}"
repo="$(mktemp -d)"
# The PATH for the setup isolation check
bin="$(mktemp -d)"
# Anything else: a throwaway tool cache, version files
scratch="$(mktemp -d)"
readonly broken_symlink unpinned_image here repo bin scratch
ln -sf missing.txt "${broken_symlink}"
# fails DL3006: the base image has no tag
printf 'FROM ubuntu\n\nCMD ["echo", "hello"]\n' >"${unpinned_image}"
trap 'rm -f "${broken_symlink}" "${unpinned_image}"; rm -rf "${repo}" "${bin}" "${scratch}"' EXIT

fail() {
  local -r message="${*}"
  echo "FAIL: ${message}"
  failures="$((failures + 1))"
}

# Checks `lint detect`'s output for the given arguments
detects() {
  local -r description="${1}" expected="${2}" args=("${@:3}")
  local actual
  actual="$("${lint}" detect "${args[@]}" 2>&1)"
  readonly actual
  if [[ ${actual} != "${expected}" ]]; then
    fail "${description}: expected ${expected}, got ${actual}"
  else
    echo "ok: ${description}"
  fi
}

# Runs the linter with the given arguments, and checks its exit status and that its output (stdout
# and stderr) matches the glob
lints() {
  local -r description="${1}" expected="${2}" pattern="${3}" args=("${@:4}")
  local actual
  output="$("${lint}" "${args[@]}" 2>&1)"
  actual="${?}"
  readonly actual
  # shellcheck disable=SC2053  # the pattern is a glob
  if ((actual != expected)) || [[ ${output} != ${pattern} ]]; then
    echo "${output}"
    fail "${description}: expected exit ${expected} and output matching ${pattern}, got ${actual}"
  else
    echo "ok: ${description}"
  fi
}

detects 'detect tests/pass' '["actions","docker","go","kotlin","pre-commit","python","shell","terraform","woke","yaml"]' tests/pass

if ! output="$("${lint}" run tests/pass 2>&1)"; then
  echo "${output}"
  fail "tests/pass"
else
  echo 'ok: tests/pass'
fi

# python passes and yaml fails, so only yaml is shown. Without a command, so run is assumed.
output="$("${lint}" -q -l python,yaml tests/pass/python tests/fail/yaml/trailing-spaces 2>&1)"
status="${?}"
if [[ ${status} -ne 1 || ${output} == *'Linting python'* || ${output} != *'Linting yaml........................FAIL'*'trailing spaces'* ]]; then
  echo "${output}"
  fail "quiet: expected exit 1 with only the yaml group and its output, got ${status}"
else
  echo 'ok: quiet shows only the languages that fail'
fi

output="$(LINT_YAMLLINT_CONFIG=missing.yml "${lint}" run --languages python,yaml tests/pass 2>&1)"
status="${?}"
if [[ ${status} -ne 2 || ${output} == *'Linting python'* ]]; then
  echo "${output}"
  fail "invalid input: expected exit 2 before anything ran, got ${status}"
else
  echo 'ok: invalid input stops everything up front'
fi

# This golangci-lint version is never installed, and the system dirs won't have one to fall back on
# (unlike, e.g., Homebrew's), so only the go checks should be skipped. Uses this Bash, since PATH no
# longer finds a modern one, and this git, rather than whatever old one the system dirs have.
ln -s "$(command -v git)" "${bin}/git"
output="$(PATH="${bin}:/usr/bin:/bin" LINT_GOLANGCI_LINT_VERSION=0.0.1 "${BASH}" "${lint}" run --languages go,python tests/pass 2>&1)"
status="${?}"
if [[ ${status} -ne 2 || ${output} != *'Linting go..........................FAIL'*'skipping go'* ||
  ${output} != *'Linting python......................PASS'* ]]; then
  echo "${output}"
  fail "setup isolation: expected exit 2 with go skipped and python run, got ${status}"
else
  echo 'ok: a language that fails setup is skipped without stopping the others'
fi

# Without the guards, this config's hooks would run the linter again, which would run them again,
# and never finish
output="$(LINT_PRE_COMMIT_CONFIG=tests/pre-commit-nested.yaml "${lint}" run --languages pre-commit tests/pass/pre-commit 2>&1)"
status="${?}"
if ((status)); then
  echo "${output}"
  fail "nested pre-commit: expected the hooks running composite-lint to be skipped, got ${status}"
else
  echo "ok: a pre-commit config that runs composite-lint doesn't recurse"
fi

# As a hook from the repo's own pre-commit config, pre-commit already runs the other hooks, so the
# check would repeat them
output="$(PRE_COMMIT=1 LINT_PRE_COMMIT_CONFIG='' "${lint}" detect -l pre-commit,yaml tests/pass 2>/dev/null)"
if [[ ${output} != '["yaml"]' ]]; then
  fail "a hook of the repo's pre-commit config: expected the pre-commit check to be skipped, got ${output}"
else
  echo "ok: a hook of the repo's pre-commit config skips the pre-commit check"
fi
PRE_COMMIT=1 detects 'a hook of another pre-commit config keeps the check' '["pre-commit","yaml"]' \
  -l pre-commit,yaml tests/pass

# The config file, given as process substitutions
detects 'config languages' '["python","shell"]' -c <(echo 'languages: python, shell') tests/pass
detects 'options override the config' '["yaml"]' -c <(echo 'languages: python') -l yaml tests/pass
LINT_LANGUAGES=yaml detects 'the environment overrides the config' '["yaml"]' -c <(echo 'languages: python') tests/pass
detects 'excluded languages' '["python"]' -lx pre-commit,woke tests/pass/python
detects 'config excluded languages' '["python"]' -c <(echo 'exclude-languages: pre-commit woke') tests/pass/python
detects 'option languages override config excluded languages' '["woke"]' \
  -c <(echo 'exclude-languages: woke') -l woke tests/pass/python
LINT_EXCLUDE_LANGUAGES=woke detects 'environment excluded languages override config languages' '["pre-commit","python"]' \
  -c <(echo 'languages: woke') tests/pass/python
both='lint: set only one of languages and exclude-languages'
detects 'option languages and excluded languages together' "${both}" -l woke -lx yaml tests/pass/python
detects 'config languages and excluded languages together' "${both}" \
  -c <(printf 'languages: woke\nexclude-languages: yaml\n') tests/pass/python
LINT_LANGUAGES=woke LINT_EXCLUDE_LANGUAGES=yaml detects 'environment languages and excluded languages together' \
  "${both}" tests/pass/python
detects 'config and option excludes add up' '["pre-commit","woke","yaml"]' \
  -c <(echo 'exclude: tests/pass/python') -x tests/pass/shell tests/pass/python tests/pass/shell tests/pass/yaml
detects "a .go file brings in its module's go.mod" '["go","pre-commit","woke"]' tests/pass/go/main.go
detects "a .go file's module, though its go.mod is outside the config paths" '["go","pre-commit","woke"]' \
  -c <(echo 'paths: tests/pass/go/main.go') tests/pass
detects 'given paths only count within the config paths' '["pre-commit","python","woke"]' \
  -c <(echo 'paths: tests/pass/python') tests/pass

# The schema has to list exactly the keys the config file accepts
schema_keys="$(python3 -I -c 'import json, sys; print("\n".join(sorted(json.load(open(sys.argv[1]))["properties"])))' \
  composite-lint.schema.json)"
# shellcheck disable=SC1090  # config_keys, from the script
config_keys="$(source <(sed -n '/^config_keys()/,/^}/p' "${lint}") && config_keys | tr ' ' '\n' | LC_ALL=C sort)"
if [[ ${schema_keys} != "${config_keys}" ]]; then
  diff <(echo "${config_keys}") <(echo "${schema_keys}")
  fail 'the schema and the config keys differ (< script, > schema)'
else
  echo 'ok: the schema matches the config keys'
fi

output="$("${lint}" detect -c <(echo 'nope: 1') tests/pass 2>&1)"
status="${?}"
if [[ ${status} -ne 2 || ${output} != *"unknown key 'nope'"* ]]; then
  echo "${output}"
  fail "unknown config key: expected exit 2, got ${status}"
else
  echo 'ok: an unknown config key is an error'
fi

# Runs the linter in the separate repo, and checks its exit status
in_repo() {
  local -r description="${1}" expected="${2}" args=("${@:3}")
  output="$(cd "${repo}" && "${here}/${lint}" run "${args[@]}" 2>&1)"
  local -r actual="${?}"
  if ((actual != expected)); then
    echo "${output}"
    fail "${description}: expected exit ${expected}, got ${actual}"
  else
    echo "ok: ${description}"
  fi
}

git -C "${repo}" init -q
echo 'key: value' >"${repo}/no-document-start.yml"
printf 'x = "%0150d"\n' 0 >"${repo}/long_line.py"
in_repo 'the bundled config, without a repo one' 1 -l yaml
printf 'extends: default\nrules:\n  document-start: disable\n' >"${repo}/.yamllint"
in_repo "the repo's own config" 0 -l yaml
LINT_YAMLLINT_CONFIG="${here}/configs/yamllint.yml" in_repo "an input over the repo's config" 1 -l yaml
printf '[metadata]\nname = example\n' >"${repo}/setup.cfg"
printf '[flake8]\nmax-line-length = 200\n' >"${repo}/.flake8"
in_repo "the repo's config, skipping one without the tool's section" 0 -l python

# ktfmt: flags, not a config file of its own, and the .editorconfig when they enable it (as the
# bundled ones do)
printf 'fun f() {\n  g()\n}\n' >"${repo}/two_space.kt"
in_repo 'the bundled ktfmt flags: kotlinlang style' 1 -l kotlin
printf '[*.kt]\nindent_size = 2\n' >"${repo}/.editorconfig"
in_repo "the bundled ktfmt flags: the repo's .editorconfig" 0 -l kotlin
printf -- '--kotlinlang-style\n' >"${repo}/.ktfmt"
in_repo "the repo's ktfmt flags" 1 -l kotlin
printf -- '--enable-editorconfig\n--do-not-remove-unused-imports\n' >"${repo}/.ktfmt"
in_repo 'ktfmt flags with --enable-editorconfig and others' 0 -l kotlin
printf -- '--stdin-name=x.kt\n' >"${repo}/.ktfmt"
in_repo 'ktfmt flags that stop the check' 2 -l kotlin
rm "${repo}/two_space.kt" "${repo}/.editorconfig" "${repo}/.ktfmt"

# Only the first argument is the command, so after an option, `run` is a path
mkdir "${repo}/run"
printf 'key: value   \n' >"${repo}/run/bad.yml"
output="$(cd "${repo}" && "${here}/${lint}" -l yaml run 2>&1)"
status="${?}"
if [[ ${status} -ne 1 || ${output} != *'run/bad.yml'* ]]; then
  echo "${output}"
  fail "a command word after an option: expected it linted as a path, got ${status}"
else
  echo 'ok: a command word after an option is a path'
fi
rm -r "${repo:?}/run"

# The repo's own version files, over the bundled versions. Physical path, as git reports it (macOS's
# /var is a symlink)
echo 1.2.3 >"${repo}/.terraform-version"
echo 3.10 >"${repo}/.python-version"
echo 0.9.0 >"${repo}/.shellcheck-version"
echo 1.25 >"${repo}/.go-version"
echo 21 >"${repo}/.java-version"
output="$(cd "${repo}" && "${here}/${lint}" versions -l go,kotlin,python,shell,terraform 2>&1)"
if [[ ${output} != *'terraform-version 1.2.3'* || ${output} != *'shellcheck v0.9.0'* ||
  ${output} != *"python-version-file $(cd "${repo}" && pwd -P)/.python-version"* ||
  ${output} != *"java-version-file $(cd "${repo}" && pwd -P)/.java-version"* ||
  ${output} != *"go-version-file $(cd "${repo}" && pwd -P)/.go-version"* ]]; then
  echo "${output}"
  fail "the repo's version files: expected them to be used"
else
  echo "ok: the repo's version files"
fi
printf 'module example\n\ngo 1.24\n' >"${repo}/go.mod"
output="$(cd "${repo}" && "${here}/${lint}" versions -l go 2>&1)"
if [[ ${output} != *'go-version-file go.mod'* ]]; then
  echo "${output}"
  fail "go.mod over .go-version: expected go.mod"
else
  echo 'ok: go.mod over .go-version'
fi
rm "${repo}"/.*-version "${repo}/go.mod"
output="$(cd "${repo}" && "${here}/${lint}" versions -l go 2>&1)"
if [[ ${output} != *"go-version-file ${here}/versions/.go-version"* ]]; then
  echo "${output}"
  fail "no go.mod or .go-version: expected the bundled version"
else
  echo 'ok: the bundled Go version, without go.mod or .go-version'
fi

# Which files: each step adds a failing one, which only the step about it should pick up
printf 'ignored.yml\n.hidden/\nnode_modules/\n' >"${repo}/.gitignore"
mkdir -p "${repo}/node_modules/pkg" "${repo}/a/node_modules" "${repo}/.hidden"
printf 'key: value   \n' >"${repo}/node_modules/pkg/bad.yml"
printf 'key: value   \n' >"${repo}/a/node_modules/bad.yml"
LINT_INCLUDE_IGNORED=true in_repo 'node_modules is excluded by default, at any depth' 0 -l yaml
printf 'key: value   \n' >"${repo}/.hidden/bad.yml"
LINT_INCLUDE_IGNORED=true in_repo 'ignored hidden files are skipped' 0 -l yaml
LINT_INCLUDE_IGNORED=true LINT_INCLUDE_HIDDEN=true in_repo 'ignored hidden files with include-hidden' 1 -l yaml
printf 'key: value   \n' >"${repo}/ignored.yml"
in_repo 'ignored files are skipped by default' 0 -l yaml
LINT_INCLUDE_IGNORED=true in_repo 'ignored files with include-ignored' 1 -l yaml
# fails only through node_modules, now no longer excluded
LINT_INCLUDE_IGNORED=true LINT_EXCLUDE=ignored.yml in_repo 'excludes replace the defaults' 1 -l yaml
LINT_INCLUDE_IGNORED=nope in_repo 'include-ignored must be true or false' 2 -l yaml
LINT_INCLUDE_IGNORED=true LINT_INCLUDE_HIDDEN=nope in_repo 'include-hidden must be true or false' 2 -l yaml
LINT_INCLUDE_HIDDEN=true in_repo 'include-hidden requires include-ignored' 2 -l yaml

# In GitHub Actions: each language's output in a group titled with its result, and warnings and
# errors as annotations
GITHUB_ACTIONS=true lints 'GitHub Actions: groups and a warning annotation' 1 \
  '*::group::Linting yaml*FAIL*trailing spaces*::endgroup::*::warning::no shell files found*' \
  run -l yaml,shell tests/fail/yaml/trailing-spaces
lints 'a language without files is skipped, with a warning' 0 '*lint: warning: no shell files found*' \
  run -l shell tests/pass/yaml

# Installing into an empty cache: a tool that can't be installed fails on its own (here, versions
# that don't exist, from a release download and from pip), and pruning removes other versions
cache="${scratch}/cache"
mkdir -p "${cache}/tools/shellcheck/v9.9.9" "${cache}/venv/yamllint-9.9.9"
GITHUB_ACTIONS=true LINT_CACHE="${cache}" LINT_PRUNE=true LINT_SHELLCHECK_VERSION=0.0.1 \
  LINT_YAMLLINT_VERSION=0.0.0 lints 'install failures, as error annotations, and pruning' 2 \
  "*Installing shellcheck v0.0.1 from https://github.com/koalaman/shellcheck/*::error::failed to install shellcheck v0.0.1*Installing yamllint 0.0.0 with pip*::error::failed to install yamllint 0.0.0*Pruning ${cache}/tools/shellcheck/v9.9.9*Pruning ${cache}/venv/yamllint-9.9.9*" \
  install -l shell,yaml
if [[ -e ${cache}/tools/shellcheck/v9.9.9 || -e ${cache}/venv/yamllint-9.9.9 ]]; then
  fail 'pruning: expected the other versions to be deleted'
fi

# Version settings
printf '# pinned\n\n0.9.0\n' >"${scratch}/shellcheck-version"
printf '# nothing pinned\n' >"${scratch}/empty-version"
LINT_SHELLCHECK_VERSION_FILE="${scratch}/shellcheck-version" lints 'a version file' 0 '*shellcheck v0.9.0*' \
  versions -l shell
LINT_SHELLCHECK_VERSION_FILE="${scratch}/empty-version" lints 'a version file without a version' 2 \
  '*no version found for shellcheck*' versions -l shell
LINT_SHELLCHECK_VERSION_FILE="${scratch}/missing" lints 'a missing version file' 2 \
  '*LINT_SHELLCHECK_VERSION_FILE: * not found*' versions -l shell
LINT_SHELLCHECK_VERSION=0.9.0 LINT_SHELLCHECK_VERSION_FILE="${scratch}/shellcheck-version" \
  lints 'a version and a version file' 2 \
  '*set only one of LINT_SHELLCHECK_VERSION and LINT_SHELLCHECK_VERSION_FILE*' versions -l shell
LINT_GO_VERSION=1.25 lints "a runtime's version" 0 '*go-version 1.25*' versions -l go
LINT_GO_VERSION=1.25 LINT_GO_VERSION_FILE=go.mod lints "a runtime's version and version file" 2 \
  '*set only one of LINT_GO_VERSION and LINT_GO_VERSION_FILE*' versions -l go

# The command line
lints 'help' 0 '*Usage: lint *' --help
lints '--install only with run' 2 '*--install only applies to run*' detect -i tests/pass
lints '--quiet only with run' 2 '*--quiet only applies to run*' detect -q tests/pass
lints 'run --install' 0 '*Linting yaml*PASS*' run -i -l yaml tests/pass/yaml
LINT_NESTED=true lints "inside composite-lint's pre-commit check, it skips" 0 \
  '*skipping; already running inside*' detect

detects 'quoted config values' '["python","shell"]' -c <(echo 'languages: "python, shell"') tests/pass
detects 'single-quoted config values' '["yaml"]' -c <(echo "languages: 'yaml'") tests/pass
# custom excludes keep zizmor and woke from searching the paths themselves, so they're given the files
lints 'zizmor and woke given the files' 0 '*Linting actions*PASS*Linting woke*PASS*' \
  run -l actions,woke -x nothing tests/pass/actions
# after the first directory, the rest are linted in parallel
lints 'terraform directories in parallel' 1 '*Linting terraform*FAIL*-- tests/fail/terraform/fmt*' \
  run -l terraform tests/pass/terraform tests/fail/terraform/fmt

for case in tests/fail/*/*/; do
  case="${case%/}"
  lang="${case#tests/fail/}"
  lang="${lang%%/*}"
  expect="$(<"${case}/expect")"

  if output="$("${lint}" run --languages "${lang}" "${case}" 2>&1)"; then
    echo "${output}"
    fail "${case}: passed"
  # case dirs are often named after the rule, so don't let the paths in the output satisfy the
  # expectation
  elif ! grep -Eq -- "${expect}" <<<"${output//"${case}"/}"; then
    echo "${output}"
    fail "${case}: output didn't match /${expect}/"
  else
    echo "ok: ${case}"
  fi
done
readonly failures

if ((failures)); then
  echo "${failures} failure(s)"
  exit 1
fi
echo 'All passed'
