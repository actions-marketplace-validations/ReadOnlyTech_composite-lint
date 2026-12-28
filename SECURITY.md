# Security Policy

## Report a vulnerability

Open a public issue at https://github.com/ReadOnlyTech/composite-lint/issues.
Write these items in the issue:

- The affected part: the action, `bin/lint.sh`, a bundled configuration, or a
  bundled tool version.
- The steps that cause the problem.
- The result of the problem.

If the vulnerability is in a bundled tool (for example, ShellCheck or zizmor),
report it to the project of that tool.

This project does not currently need overly-cautious private disclosure.

## Response

The maintainers reply on the issue. If the vulnerability is severe, we reply
immediately. We give credit to the reporter in the fix.

If the vulnerability is in a bundled tool, we update the pinned version of that
tool after its project releases a fix.

## Supported versions

We support only the latest release. Each floating tag (`latest`, `vX`, `vX.Y`)
points to the latest release in its series. We release each fix as a new
version. We do not backport fixes to earlier versions.
