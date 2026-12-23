# Security Policy

## Supported versions

Only the latest release, and `main`, receive security fixes. **Check for updates**, in the app's settings, tells you when there is a new one; it is off by default.

## Checking a release

Releases are signed with a self-signed certificate, which only keeps the app's permissions from one version to the next: it proves nothing about who built them. What does is the attestation each release after 0.1.0 carries, signed by GitHub, of the commit and the workflow that built the disk image:

```sh
gh attestation verify PixelsMatters-<version>.dmg --repo Evariops/PixelsMatters
```

## What the app can do

- It holds the Accessibility and Screen Recording permissions once you grant them. The hardened runtime keeps other processes from injecting code into it to use them.
- It runs one command as root, when you install or remove the intermediate resolutions of a display, after macOS has asked for an administrator's password: it writes or deletes one file in `/Library/Displays`.
- It makes no network request, unless you turn on **Check for updates**: one a day, to `api.github.com`.

## Reporting a vulnerability

Please **do not open a public issue** for a security problem.

Report it privately through [GitHub's private vulnerability reporting](https://github.com/Evariops/PixelsMatters/security/advisories/new) ("Report a vulnerability"). You should get an answer within a few days.

Include a description of the issue, the steps to reproduce it, and the version or commit affected.
