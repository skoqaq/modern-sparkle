# Changelog

User-facing version is the root `VERSION` file (`YYYY.mm` or `YYYY.mm.NNN`). This log only records **git history already on the branch**, not unverified test claims.

## 2027.01.003

Release bump: `61e7d83` `chore(release): bump tree to 2027.01.003`.

Subsequent commits on this worktree (`61e7d83..2a9d686`):

- `66f3ac1` fix(electron): override glob to 15.0.20 in build tools lockfile
- `3e6b3d9` feat(modern): full-width settings views and qa-isolated e2e gates
- `875d762` docs(test): record 20270101 layout rerun and emulator gaps
- `64682ba` fix(android): harden backup share and vpn permission lifecycle
- `a0950f8` fix(modern): mobile insets, dialog widths, and linux tun controls
- `2a9d686` fix(core): force allow-lan off on android vpn runtime yaml

Earlier 2027.01.003 packaging/CI work included in the bump's parents: ModernSparkle artifact names, arm64 release gate, subconverter sha256 sidecar, service local-core fallback. See `git log 61e7d83`.
