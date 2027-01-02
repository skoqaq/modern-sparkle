# Changelog

User-facing version is the root `VERSION` file (`YYYY.mm` or `YYYY.mm.NNN`). This log only records **git history already on the branch**, not unverified test claims.

## 2027.01.001

Release bump: `15f4676` `chore(release): set tree version to 2027.01.001`.

Notable changes since `2027.01.003`:

- `d275db6` fix(electron): drop stale interface binding and fix tray menu clicks
- `0715db9` fix(electron): stabilize tray refresh, dns bootstrap, and profile mtimes
- `3749b67` docs(service): document SAFETY invariants for JobGuard
- `7291500` style(modern): format core sources and clear clippy warnings
- `f466c85` fix(modern): remove invalid override annotation in test
- `c4c3d19` fix(powershell): resolve PSScriptAnalyzer warnings
- `1696d85` feat(modern): generate age key pairs in backup export dialog
- `f63fb23` fix(electron): remove duplicate modal cancel and fill backup segments
- `9f9b459` fix(electron): restrict controller endpoint to loopback
- `76647e5` fix(services): bind core process to kill-on-close job object

Dependency adaptation (working tree): upgraded `ClashElectron/app` `@types/node` to `^26.6.12` and `typescript` to `^6.0.3` (removing deprecated `baseUrl` from `tsconfig*.json`); `typescript@7.1.2` is blocked by `vue-tsc@3.4.5` resolving `typescript/lib/tsc`.

## 2027.01.003

Release bump: `9d34439` `chore(release): bump tree to 2027.01.003`.

Subsequent commits on this worktree (`9d34439..045f552`):

- `1acfaed` fix(electron): override glob to 15.0.20 in build tools lockfile
- `6c6106d` feat(modern): stretch core, general, and settings views to full width
- `964e546` build(modern): add integration_test dependency
- `6a0dbb2` test(modern): add qa-isolated e2e gates and cold-launch smoke
- `06a07fe` docs(test): add 20270101 control and env matrices
- `a4cef70` test(tools): add qa isolation, emulator, and installer probe scripts
- `cff76da` docs(test): record 20270101 layout rerun and emulator gaps
- `ddb4e95` fix(android): harden backup share and vpn permission lifecycle
- `f5570c3` fix(modern): mobile insets, dialog widths, and linux tun controls
- `045f552` fix(core): force allow-lan off on android vpn runtime yaml

Earlier 2027.01.003 packaging/CI work included in the bump's parents: ModernSparkle artifact names, arm64 release gate, subconverter sha256 sidecar, service local-core fallback. See `git log 9d34439`.
