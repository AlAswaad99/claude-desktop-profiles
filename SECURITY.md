# Security policy

This project registers a handler for `claude://` links and runs PowerShell on your machine, so security reports are welcome.

## Reporting a vulnerability

Please report it privately through GitHub: **Security > Report a vulnerability** on this repository. Don't open a public issue for it.

Include what an attacker could do, the steps to reproduce, and the Windows and Claude Desktop versions you used. You'll get a reply within a week.

## Scope

- The installer, uninstaller and the link router in this repository.
- Not Claude Desktop itself: report those issues to Anthropic.

## Verifying what you run

Only install from this repository's `main` branch or a tagged release, and read `install.ps1` before you run it. Everything it changes is under `HKCU` (your user only) and the profiles folder.
