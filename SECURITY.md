# Security Policy

## Supported versions

This project is a set of Bash scripts with no released versions. Only the
latest commit on `main` receives security fixes.

| Version | Supported |
| ------- | --------- |
| `main`  | Yes       |
| Older commits | No  |

## Scope

This script runs as root on a machine you are configuring. Security issues of
particular interest include:

- Privilege escalation, or unsafe handling of `sudo`, root-only paths, or temporary files.
- Command injection through arguments, environment variables, or values read from the network or from package metadata.
- Changes that weaken the machine's security, such as leaving `ufw` disabled, exposing services, or disabling signature checks for apt repositories, NVIDIA drivers, or Flathub.
- Insecure DNS or time-sync configuration that a network attacker could abuse.
- Unverified downloads, or repository URLs that can be redirected.

Problems in the software this script installs (Ubuntu packages, GNOME, NVIDIA
drivers, Flatpak apps) should be reported to their upstream projects. Report
them here only if this script's configuration makes them worse.

## Reporting a vulnerability

**Please do not open a public issue for a security problem.**

Report it privately through GitHub's
[private vulnerability reporting](https://github.com/pszndr/ubuntu-server-stock-gnome/security/advisories/new).

Include, if you can:

- A description of the issue and its impact.
- The commit or file and line where it occurs.
- Steps to reproduce, or a proof of concept. Please run tests against a disposable VM, not a machine you rely on.

You can expect:

- An acknowledgement within 7 days.
- An assessment and, if the report is accepted, a plan and timeline for a fix within 30 days.
- Credit in the advisory, unless you ask to remain anonymous.

If the report is declined, we will explain why.

## Safe harbor

Good-faith research that follows this policy is welcome. Do not access data
that is not yours, do not disrupt other people's systems, and do not publish
details before a fix is available or 90 days have passed, whichever comes first.
