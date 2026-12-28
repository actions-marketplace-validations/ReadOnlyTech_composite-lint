#!/usr/bin/env python3
"""Tests .github/scripts/bump_tool_versions.py: updating a pinned version in its
file, choosing the version, the cooldown and tag lookups (against this repo's real
tags), and the command line. Requires an authenticated `gh` CLI."""
import contextlib
import datetime
import io
import json
import pathlib
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]
                       / ".github" / "scripts"))
import bump_tool_versions as bump  # noqa: E402

REPO = "ReadOnlyTech/composite-lint"
SECOND = datetime.timedelta(seconds=1)


def utc(text):
    return datetime.datetime.fromisoformat(text)


class Bump(unittest.TestCase):
    """bump() against a file in a temporary REPO_ROOT, with the tool's releases,
    their ages and their commits stubbed."""
    AVAILABLE = ["1.2.0", "1.3.0", "1.3.1", "2.0.0"]

    def bump(self, text, pattern, available=AVAILABLE, too_new=(),
             usable=None):
        with tempfile.TemporaryDirectory() as root:
            path = pathlib.Path(root, "pinned")
            path.write_text(text)
            out = io.StringIO()
            with mock.patch.object(bump, "REPO_ROOT", pathlib.Path(root)), \
                    mock.patch.object(bump, "releases", return_value=available), \
                    mock.patch.object(
                        bump, "old_enough",
                        side_effect=lambda repo, tag: tag[1:] not in too_new), \
                    mock.patch.object(bump, "commit",
                                      return_value={"sha": "b" * 40}), \
                    contextlib.redirect_stdout(out):
                bump.bump("Tool", "owner/tool", "v", "pinned", pattern, usable)
            return path.read_text(), out.getvalue()

    def test_updates_a_version_file_keeping_its_v(self):
        text, out = self.bump("v1.2.0\n", bump.VERSION_FILE)
        self.assertEqual(text, "v1.3.1\n")
        self.assertEqual(out, "Tool 1.2.0 -> 1.3.1\n")

    def test_skips_versions_in_their_cooldown(self):
        text, out = self.bump("1.2.0\n", bump.VERSION_FILE, too_new={"1.3.1"})
        self.assertEqual(text, "1.3.0\n")
        self.assertIn("Tool 1.3.1 skipped: under 7 days old\n", out)

    def test_leaves_the_newest_version(self):
        self.assertEqual(self.bump("v1.3.1\n", bump.VERSION_FILE),
                         ("v1.3.1\n", ""))

    def test_skips_a_version_not_yet_usable(self):
        text, out = self.bump("v1.2.0\n", bump.VERSION_FILE,
                              usable=lambda version, match: False)
        self.assertEqual(text, "v1.2.0\n")
        self.assertEqual(out, "Tool 1.2.0 -> 1.3.1 skipped: not yet usable\n")

    def test_updates_a_frozen_rev_and_its_commit(self):
        text, _ = self.bump(
            f"  - repo: x\n    rev: {'a' * 40}  # frozen: v6.0.0\n",
            bump.FROZEN_REV, available=["6.0.0", "6.1.0"])
        self.assertEqual(
            text, f"  - repo: x\n    rev: {'b' * 40}  # frozen: v6.1.0\n")

    def test_changes_only_the_version_in_a_config(self):
        pattern = next(t[4] for t in bump.TOOLS if t[0] == "TFLint ruleset")
        config = 'plugin "terraform" {\n  version = "%s"\n  enabled = true\n}\n'
        text, _ = self.bump(config % "1.2.0", pattern)
        self.assertEqual(text, config % "1.3.1")


class Newest(unittest.TestCase):
    AVAILABLE = ["1.2.0", "1.3.0", "1.3.1", "2.0.0", "3.15.4", "3.16.0",
                 "3.16.1"]

    def newest(self, current, old_enough=lambda version: True):
        return bump.newest(self.AVAILABLE, current, old_enough)

    def test_newest_in_the_major_version(self):
        self.assertEqual(self.newest("1.2.0"), "1.3.1")

    def test_falls_back_past_versions_too_new(self):
        self.assertEqual(self.newest("1.2.0", lambda v: v != "1.3.1"), "1.3.0")

    def test_keeps_the_current_version_if_all_are_too_new(self):
        self.assertEqual(self.newest("1.2.0", lambda v: False), "1.2.0")

    def test_keeps_the_precision(self):
        self.assertEqual(self.newest("3.15", lambda v: v != "3.16.1"), "3.16")

    def test_keeps_the_current_version_if_newest(self):
        self.assertEqual(self.newest("3.16"), "3.16")

    def test_only_release_tags_are_versions(self):
        self.assertEqual(bump.numbers("v1.2"), (1, 2))
        self.assertEqual(bump.numbers("v1.2.0-rc1"), ())
        self.assertEqual(bump.numbers("main"), ())


class Releases(unittest.TestCase):
    def test_lists_this_repos_releases_without_the_prefix(self):
        versions = bump.releases(REPO, "v")
        self.assertIn("0.0.7", versions)
        self.assertTrue(all(bump.numbers(v) for v in versions))

    def test_leaves_out_prereleases_and_other_tags(self):
        refs = [{"ref": f"refs/tags/{t}"} for t in ("v1.0.0", "v1.1.0-rc1", "vnext")]
        with mock.patch.object(bump, "gh_list", return_value=refs):
            # a repo of its own, since releases() is cached
            self.assertEqual(bump.releases("owner/stub", "v"), ["1.0.0"])


class SetupPythonVersion(unittest.TestCase):
    MANIFEST = [
        {"version": "3.16.1", "stable": True, "files": [{"platform": "linux"}]},
        {"version": "3.17.0b1", "stable": False, "files": [{"platform": "linux"}]},
        {"version": "3.18.0", "stable": True, "files": [{"platform": "darwin"}]},
    ]

    def usable(self, version):
        data = json.dumps(self.MANIFEST).encode()
        with mock.patch.object(bump.urllib.request, "urlopen",
                               side_effect=lambda url: io.BytesIO(data)):
            return bump.setup_python_version(version, None)

    def test_a_stable_linux_release(self):
        self.assertTrue(self.usable("3.16.1"))

    def test_a_minor_pin_by_any_of_its_patches(self):
        self.assertTrue(self.usable("3.16"))
        # 3.1 isn't 3.16
        self.assertFalse(self.usable("3.1"))

    def test_not_a_prerelease_or_other_platforms_only(self):
        self.assertFalse(self.usable("3.17"))
        self.assertFalse(self.usable("3.18"))


class Cooldown(unittest.TestCase):
    def test_release_uses_its_publish_date(self):
        # v0.0.7's release was published well after its commit
        released = utc("2026-11-03T03:38:50Z")
        self.assertEqual(bump.released(REPO, "v0.0.7"), released)
        self.assertLess(utc(bump.commit(REPO, "v0.0.7")["date"]), released)
        self.assertFalse(bump.old_enough(REPO, "v0.0.7",
                                         released + bump.COOLDOWN - SECOND))
        self.assertTrue(bump.old_enough(REPO, "v0.0.7",
                                        released + bump.COOLDOWN))

    def test_tag_without_release_uses_its_commit_date(self):
        # `latest` moves with each release, so its date isn't fixed
        committed = utc(bump.commit(REPO, "latest")["date"])
        self.assertEqual(bump.released(REPO, "latest"), committed)
        self.assertFalse(bump.old_enough(REPO, "latest",
                                         committed + bump.COOLDOWN - SECOND))
        self.assertTrue(bump.old_enough(REPO, "latest",
                                        committed + bump.COOLDOWN))

    def test_other_errors_than_no_release_fail(self):
        failed = subprocess.CompletedProcess([], 1, "", "HTTP 500: Server Error")
        with mock.patch.object(bump.subprocess, "run", return_value=failed), \
                self.assertRaises(subprocess.CalledProcessError):
            bump.released("owner/repo", "v1.0.0")


class CommandLine(unittest.TestCase):
    def test_tools_by_their_command_line_names(self):
        self.assertEqual(bump.key("TFLint ruleset"), "tflint-ruleset")
        self.assertEqual(bump.parse_args(["TFLint", "Terraform"]),
                         ["tflint", "terraform"])

    def test_an_unknown_tool_is_an_error(self):
        with contextlib.redirect_stderr(io.StringIO()) as err, \
                self.assertRaises(SystemExit) as raised:
            bump.parse_args(["nope"])
        self.assertEqual(raised.exception.code, 2)
        self.assertIn("unknown tools: nope", err.getvalue())

    def test_bumps_the_selected_tools_or_all(self):
        with mock.patch.object(bump, "bump") as mock_bump:
            bump.main(["woke"])
            self.assertEqual([c.args[0] for c in mock_bump.call_args_list], ["woke"])
            mock_bump.reset_mock()
            bump.main([])
            self.assertEqual(mock_bump.call_count, len(bump.TOOLS))


if __name__ == "__main__":
    unittest.main(verbosity=2)
