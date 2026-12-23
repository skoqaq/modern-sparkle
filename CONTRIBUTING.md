# Contributing

Thanks for taking a look. This repository hosts three products that share one tree:

- `ClashElectron/` — Electron rebuild of Clash for Windows (`CFW Mihomo`, editions Classic and MIUIX)
- `ClashNative/` — Flutter UI (`desktop/`) + Go stdio bridge (`bridge/`) + Rust system helper (`system/`)
- `ClashModern/` — Flutter UI (`app/`) + Rust `cdylib` core (`core/`) for Windows/Linux/Android, Rust SCM host (`core-service/`), Go JNI Android core (`android_core/`)
- `subconverter/`, `sub-web/` — shared local `subconverter` runtime and web UI

Architecture, build pipelines, test commands and signing contracts live in [`AGENTS.md`](AGENTS.md); read the relevant section before changing a product. `docs/HANDOVER.md` is a dated work log, not authoritative.

## Development

- Toolchains, pinned versions and per-product build commands are documented in `AGENTS.md`.
- Release artifacts go to `dist/<Product>/` with `SHA256SUMS.txt`; never edit `.build/` or `dist/` as source.
- Never commit signing material, keystores, `key.properties`, `local.properties` or TOTP seeds. See [`SECURITY.md`](SECURITY.md).

## Before opening a pull request

Run the formatters and linters for the languages you touched:

- Dart: `dart format lib test`; `flutter analyze --no-fatal-infos`
- Rust: `cargo fmt --all`; `cargo clippy --workspace --all-targets --locked`
- Go: `gofmt -l .`; `go vet ./...`
- Python: `python -m ruff check .`; `python -m ruff format .`
- PowerShell: `Invoke-ScriptAnalyzer -Path <files> -Settings ./PSScriptAnalyzerSettings.psd1`

The same gates run in CI (`.github/workflows/ci.yml`). Keep pull requests focused, describe the user-visible change, and link related issues.

## Commit messages

Use conventional-commit prefixes (`feat`, `fix`, `perf`, `docs`, `ci`, `chore`); the existing history follows them.

## Security

Do not report vulnerabilities in public issues. Use GitHub private vulnerability reporting (see `SECURITY.md`).
