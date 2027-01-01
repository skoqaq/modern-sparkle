# Changelog

User-facing version is the root `VERSION` file (`YYYY.mm` or `YYYY.mm.NNN`). This log only records **git history already on the branch**, not unverified test claims.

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
