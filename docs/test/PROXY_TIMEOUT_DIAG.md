# Proxy timeout and service-mode diagnostic tree

Read-only. Do **not** toggle system proxy, TUN, or routing. Do **not** `sc stop` live services.

## Timeout map (source, this worktree)

| Layer | Path | Limit |
| :--- | :--- | :--- |
| Native UI RPC (slow) | `ClashNative/desktop/lib/bridge.dart` `_slowMethods` | 10 min (`update-core`, `update-mmdb`) |
| Native UI RPC (default) | same | 90 s then `onTimeout` |
| Native HTTP to Mihomo | `ClashNative/bridge/core.go` | 12 s; 65 s if route contains `/delay?` |
| Native delay query | `latencyTimeout` setting default 5000 ms, passed to `/group|proxies/.../delay` | 5 s unless settings override |
| Modern engine HTTP | `ClashModern/core/src/engine.rs` `request_raw` | connect 10 s; 65 s on `/delay?`; else 12 s |
| Modern delay | `ClashModern/core/src/dispatch.rs` `latencyTimeout` default 5000 | 5 s |
| Modern core update | `coreupd.rs` | connect 30 s, body 180 s |
| Modern geo | `geo.rs` | connect 20 s, body 75 s |
| Modern fetch | `fetch.rs` `FETCH_TIMEOUT` | see source |
| Subconverter probe | Electron `package-subconverter.ps1` / Native `subconverter.go` / Modern `subsconv.rs` | ~800 ms – 2 s |
| Electron JS sandbox | `spawnSync` 4500 ms (see `docs/CODE_REVIEW.md`) | 4.5 s, main-thread |
| TAP helper | `ClashNative/bridge/tap.go` | 8 s context |

UI 90 s vs Mihomo download 3 min was previously remapped for Native slow methods (HANDOVER archive). If a timeout still fires, identify **which layer** from the table before changing settings.

## Decision tree

1. **UI shows timeout, core still running**
   - Native: `onTimeout` in `main.dart` → which `method`?
   - If method is `state` / `service-status` / `profile-times`, treat as poll, not user download.
   - If `update-core` / `update-mmdb`, wait up to 10 min; check network to GitHub/MetaCubeX.
2. **Delay test all fail ~5 s**
   - `latencyTimeout` / `latencyUrl` in settings YAML.
   - Engine HTTP 65 s should wrap the 5 s Mihomo delay; if 12 s errors on delay routes, `/delay?` substring missing.
3. **Service mode: UI up, traffic dead**
   - Product: Classic/MIUIX `CFWMihomo*`, Native `CFWNativeMihomo`, Modern `CFWModernMihomo`.
   - Read-only: `Get-Service`, `sc.exe qc` (query). Do not stop.
   - Confirm ImagePath is the **install** binary, not a user-writable copy (`THREAT-MODEL.md` I4).
   - Local fallback: Native/Modern already fall back to local core when service start fails (commits `2555972`, `85eefe4`).
4. **System proxy PAC / Enable mismatch**
   - Do not write `ProxyEnable`. Snapshot only: `tools/host-pollution-snapshot.ps1`.
5. **Subconverter convert hangs**
   - 800 ms local probe; process not discovered → check `CFW_SUBCONVERTER_DIR` then Program Files, never `%LOCALAPPDATA%`.

## Script

`tools/diagnose-proxy-timeout.ps1` prints the tree, queries services, and optionally `sc qc`. No TUN/proxy writes.
