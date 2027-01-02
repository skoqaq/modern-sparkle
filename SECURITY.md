# Security Policy

## Supported Versions

Only the latest release (`2027.01.001` series, tracking root [VERSION](VERSION)) receives security fixes across the active desktop and mobile targets.

## Reporting a Vulnerability

Please **do not** open a public GitHub issue for security vulnerabilities.

Instead, report them privately using GitHub **Private vulnerability reporting** (Security tab -> Report a vulnerability) or **Security advisories** on this repository.

Please include:
- The affected product (`ClashElectron/`, `ClashNative/`, `ClashModern/`, or `sub-web/`) and platform (Windows / Linux / Android)
- Steps to reproduce or a minimal proof of concept
- Any relevant impact assessment (privilege escalation, secret exposure, arbitrary code execution, etc.)

We will acknowledge reports as soon as possible and coordinate a fix before public disclosure.

## Secrets and Signing Material

- Release signing keys, Android keystores (`key.properties`, `*.keystore`, `*.jks`), and 2FA/TOTP credentials are never stored in this repository.
- If you fork or build from source, use your own signing material or the unsigned build flags documented in `AGENTS.md`.
