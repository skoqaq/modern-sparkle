# CI Gate Draft (2027-01-01)

Status: **draft**. Only the ruff pin is applied. Release permissions are not changed.
Release job permissions are **not** changed (`github-release` keeps `contents: write` as today).

Base ref in this worktree: `2a9d686`.

## Current pins (verified in YAML)

| Action | SHA | Comment in tree |
| :--- | :--- | :--- |
| `actions/checkout` | `3d3c42e5aac5ba805825da76410c181273ba90b1` | v7 |
| `actions/setup-go` | `d8cbb8045d7f43706b9177cceb36c1f91a6644d5` | v7 |
| `actions/setup-node` | `8fccf151e3ba8038c300f83b40c8fd1e94f9c5ce` | v7 |
| `actions/setup-python` | `6d4fd22b20465ccc0f7354476588e8df7c9ca0e0` | v7 |
| `actions/setup-java` | `d1374f8ac74474200d16ef8ecee22c7ae7a51880` | v6 |
| `actions/cache` / `cache/restore` | `55cc8345863c7cc4c66a329aec7e433d2d1c52a9` | v6 |
| `actions/upload-artifact` | `cf430e030ddbb5b0abf93d22962f4752f3646cd9` | v7 |
| `actions/download-artifact` | `9000827ccba6bdab643e8b6fd33ac0654aef8333` | v8 |
| `dtolnay/rust-toolchain` | `e3de266d830a87de7ef0d2a8fd0427848d6e58f1` | stable + `toolchain: 1.101.0` on CI |
| `subosito/flutter-action` | `65e5822761c45b7f5db6a348c78e39e77e3ff2dc` | v2, Flutter `3.50.4` |
| `gradle/actions/setup-gradle` | `e8fca55a592a1b6a1217db26eec54c8faaf5aceb` | v6 |
| `dependabot/fetch-metadata` | `25dd0e34f4fe68f24cc83900b1fe3fe149efef98` | v3 |
| `github/codeql-action/*` | `536ab0cf61cdc964bbc218ac93b5274e7c297b2c` | v4.39.7 |

Workflow-level `permissions: contents: read` on `ci.yml` and `release.yml`. Job overrides:

- `dependabot-auto-merge`: `pull-requests: write` only
- `github-release`: `contents: write` (tag-only). **Do not widen.**

`persist-credentials: false` is already set on checkout steps sampled.

## Proposed CI-only changes (patch)

1. Pin `ruff==0.17.8` in the python job. Applied in `.github/workflows/ci.yml` on this branch. The patch file remains as the original proposal.
2. Keep `tools/check-artifact-names.ps1` warn-only on CI (empty `dist/` is expected). Keep `-Strict` on `github-release` only.
3. Leave `govulncheck` and `yarn audit` as `continue-on-error` until owners want fail-closed (NEEDS_CONFIRM).
4. Do **not** add `contents: write` to Dependabot auto-merge in this draft. `gh pr merge --auto` may need it; treat as NEEDS_CONFIRM.

## Cache

Existing Cargo cache key hashes three lockfiles. Restore-keys prefix `cargo-ci-` can mix Windows x64/arm incremental targets if a runner arch collides; current key includes `runner.arch`. No change in this patch.

Gradle: release Android uses `actions/cache/restore` of the shared home written by `codeql-android.yml` on `main`. Do not give tag runs write access to that cache.

## Artifact order (`github-release`)

Today: one `download-artifact` with `pattern: '*-${{ version }}'`, `merge-multiple: true`, then `mv` nested files, then unsorted `sha256sum -- *.zip *.apk *.exe *.deb *.AppImage *.tar.gz` and unsorted `gh release create` globs.

Suggested (not applied): `sha256sum` via `find dist -maxdepth 1 -type f | sort` so SHA256SUMS.txt is stable. Do not change who can publish.

## Audit / fail-closed already present

- Electron `npm audit --omit=dev --audit-level=high` (failing)
- Flutter `--enforce-lockfile` then `--no-pub`
- Rust `--locked` + clippy `-D warnings` on windows-latest
- Go fmt/vet/test; android-core `CGO_ENABLED=0`
- PSScriptAnalyzer error-level fail

## Out of scope

Signing secrets, `environment: signing`, `ssign` concurrency group, Android keystore, and any permission raise on `github-release`.
