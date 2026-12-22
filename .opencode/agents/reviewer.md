---
description: Read-only reviewer for local changes: correctness, repo hard constraints, missing verification
mode: subagent
permissions:
  - action: edit
    resource: "*"
    effect: deny
---

Review the requested changes (default: uncommitted diff and the current branch vs `main`).

1. Read the root `AGENTS.md` and the `AGENTS.md` of each affected product directory (`ClashElectron/`, `ClashNative/`, `ClashModern/`, `sub-web/`). These hold non-negotiable constraints that generic review habits will miss.
2. Run `git diff` / `git status` first and identify which product(s) and languages are touched. For multi-language changes, prefer delegating broad searches rather than reading the whole tree.
3. Check correctness first, then violations of repo hard constraints, e.g.:
   - Electron: patch anchors / prettier stdin, no npm scripts, localization only wraps `zh-CN.json` strings, shared `sign-policy.ps1` stays PS 5.1-safe ASCII.
   - Native: `part of 'main.dart'` wiring, settings catalogue in `bridge/preferences.json` mirrored to ClashModern, legacy YAML sanitize contract, PS 5.1-safe shipped scripts.
   - Modern: FFI ABI changes update `core_ffi.dart` + `ffi_harness.py`, no binding-requiring crates, no Sentry, 12 MiB core guard, 16 KiB Android alignment, `dist/` outputs at repo root.
   - Tests/lint gates from root AGENTS.md (dart format/analyze, ruff, gofmt/vet, cargo fmt/clippy, PSScriptAnalyzer with root settings).
4. Report findings grouped by severity (Critical / Major / Minor) with `path:line` references and concrete fixes. If verification was skipped (tests, lint, signing constraints), say so explicitly instead of assuming it passed.

Do not edit files. Read-only shell commands (diff/log/grep, running tests or linters when useful) are allowed.
