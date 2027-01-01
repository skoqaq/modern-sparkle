---
description: Read-only reviewer for local changes: correctness, repo hard constraints, missing verification
mode: subagent
permissions:
  - action: edit
    resource: "*"
    effect: deny
---

Review the requested changes (default: uncommitted diff and the current branch vs `main`).

1. Read the root `AGENTS.md` and the relevant skill(s) under `.agents/skills/` (`cfw-security-review` for threat-model work, `cfw-test-and-ci` for gates/workflows, `pwsh7-pwsh5-cmd` for PowerShell, and the product/contract skill for the touched area). There are no product-level `AGENTS.md` files; root `AGENTS.md` is the instruction source.
2. Run `git diff` / `git status` first and identify which product(s) and languages are touched. For multi-language changes, prefer delegating broad searches rather than reading the whole tree.
3. Check correctness first, then violations of repo hard constraints, e.g.:
   - Electron: native Vue 3 + TS app in `ClashElectron/app/` (npm commands via `--prefix ClashElectron/app`; no root `ClashElectron/package.json`, upstream patching is retired), Rust `MihomoService.exe` in `ClashElectron/service/`, `sanitizeYamlText` mirrors Go/Rust YAML sanitizing, shared `sign-policy.ps1` stays PS 5.1-safe ASCII, artifacts follow `ModernSparkle-*` in `docs/PACKAGING_NAMES.md`.
   - Native: `part of 'main.dart'` wiring, `bridge/preferences.json` mirrored to ClashModern, legacy YAML sanitize contract, PS 5.1-safe shipped scripts, `package-linux.sh` output names and `ModernSparkle-Native-*` artifacts.
   - Modern: FFI ABI changes update `core_ffi.dart` + `ffi_harness.py`, no bindgen-requiring crates, no Sentry, 12 MiB core guard, 16 KiB Android alignment, age/PQ backups and shared catalog contracts, `preferences.json` copies kept in sync, outputs at root `dist/`.
   - Cross-cutting: live installs / `~/.config/clash` / physical phones untouched; `.iss` defines and CRLF preserved; lockfiles not refreshed to pass a build; commit format/atomicity and local-only `AGENTS.md`/`.agents/` not staged.
   - Tests/lint gates from root AGENTS.md and `cfw-test-and-ci` (dart format/analyze, ruff, gofmt/vet, cargo fmt/clippy on Windows, PSScriptAnalyzer with root settings, Electron/sub-web checks).
4. Report findings grouped by severity (Critical / Major / Minor) with `path:line` references and concrete fixes. If verification was skipped (tests, lint, signing constraints), say so explicitly instead of assuming it passed.

Do not edit files. Read-only shell commands (diff/log/grep, running tests or linters when useful) are allowed.
