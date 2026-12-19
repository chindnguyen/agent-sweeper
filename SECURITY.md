# Security Policy

## Reporting a vulnerability

Please report vulnerabilities privately through GitHub private vulnerability reporting: open the repository's **Security** tab and choose **Report a vulnerability**. Do not open a public issue or pull request for a security problem.

We aim to acknowledge a report within a few days and will coordinate a fix and disclosure with you.

## Priority scope

Agent Sweeper deletes files, so these areas matter most:

- `Executor`: anything that makes it delete or trash something it should not.
- The path allowlist: escaping it, or acting outside the home folder, project folders or `/tmp`, including through symlinks.
- Sparkle update signatures: accepting an unsigned or tampered appcast or DMG.

## Supported versions

Only the latest release receives security fixes.
