# Goal audit ledger (2027-01-02)

Tracks [goal] three-track audit on `main` (no push/sign). Evidence: code, `docs/test/cfw-0.20.21-reference.md`, WSL `cargo`/`go test`, ClashElectron `npm test`.

## Fix ledger (committed on branch)

| ID | Area | Fix | Commit area | Verified |
| --- | --- | --- | --- | --- |
| F-01 | Electron lifecycle | Core exit cleanup, syproxy clear, delay HTTP timeout | `b463827`, `3e4f13b` | npm 58/58 |
| F-02 | Electron tray | User overlay: left-click **toggle**, double-click **show**; tooltip `Clash for Windows`; no Win `setContextMenu` cache | `3e4f13b`, `1977d6d`, `5d99c35` | npm + probe (CFW is show-only; overlay is explicit) |
| F-03 | Electron proxy | mihomo IPC allowlist, TUN service gate, Allow LAN confirm | `3e4f13b` | npm |
| F-04 | Electron time | `profileTimes`, relative updated, subinfo ≥0 | `37a5521` | npm |
| F-05 | Native bridge | Cron log, redirect SSRF, IPv6 rules, DNS confirm, cron log | `8e1d94a`, `7212096` | WSL `go test` |
| F-06 | Modern core | Redirect hop guard, `redirects(0)`, cron Local, `run_due_refreshes` | `bdbeb52`+ | WSL cron/fetch tests |
| F-07 | Modern Flutter | Tray choice JSON encoding | `17d91ae` | flutter n/a local |
| F-08 | Reference | CFW 0.20.21 unpack doc + gitignore | `930254f` | manual 7z/asar |
| F-09 | Native | IDNA + subconverter token | `aaa4104` | Win `go test` |
| F-10 | Modern | IDNA + token + refresh engine test | `b0c14df` | `refresh_schedule` 2/2 |
| F-11 | Electron | Cron refresh (`18e61e0`) then **reverted** show-only click | `5d99c35` restores toggle+dblclick | typecheck |
| F-12 | Docs | Ledger + matrices | `31db7c6` | — |
| F-13 | Native/Modern | `profiles-convert-download` RPC | `28530f7`, `c132cf3` | go + protocol 5/5 |
| F-14 | Electron tray | `sync-cfw-tray-assets.ps1`, `useModeIcons` overlay paths | `1571c9d` | npm 63/63; ICO SHA = CFW |
| F-15 | Electron probe | `probe-electron-cdp.ps1` + CDP tray status | `27625b3` | tray ICO path verified live |
| F-16 | Electron probe | CDP proxy smoke + fail-closed asserts | `8fc66b2` | isolated home run 2027-01-02 |
| F-17 | Electron proxy | `syncSystemProxy` no-op when `isIsolatedHome`; probe HKCU diff | `9c4b931` | host `ProxyEnable=1` unchanged |
| F-18 | Native/Modern UI | Shared `canTurnTunOn` helper + unit tests | `61d993e` | flutter `tun_gate`+`tray_clicks` 3/3 each |
| F-19 | Audit tooling | `audit-icon-inventory.ps1` + JSON; probe `mode`/`serviceState` | `3d8d2e3` | `serviceState:not_installed` isolated |
| F-20 | Modern fetch | Loopback allowed on initial hop only (redirect SSRF kept) | `6513107` | `clashmodern_core` **178/178** |
| F-21 | Electron tray | `getTrayStatus` exposes tooltip + click overlay; probe UIA scan | `fce6405` | CDP asserts CFW tooltip |
| F-22 | Native/Modern UI | Profiles **Convert** → `profiles-convert-download`; protocol registry | `7f14099` | `protocol_test` 4/4 |

## A) Icon / tray interactivity matrix (CFW 0.20.21 vs products)

| Surface | CFW 0.20.21 evidence | Electron | Native | Modern | Status |
| --- | --- | --- | --- | --- | --- |
| Win tray L-click | show/restore only (`function S`) | **toggle** (`5d99c35`, user-required overlay) | toggle | toggle | **User overlay ≠ CFW** |
| Win tray dbl-click | none in `main.js` | **show** on all platforms | varies | varies | **User overlay ≠ CFW** |
| Tooltip | `Clash for Windows` | `CFW_TRAY_TOOLTIP` | brand string | brand string | **Electron aligned** |
| Win R-click menu | async `popUpContextMenu` | same; no cached `setContextMenu` | enhanced tray partial | vector/diamond tray | **Electron aligned** |
| Tray ICO | `tray_normal.ico` + mode PNGs | local sync → `8a5ce65e…` match | bundled | diamond / platform | **Partial** (gitignored sync) |
| `useModeIcons` | painter in `main.js` | settings only | N/A | N/A | **Open** |
| Linux tray icon | `logo_reverse_32.png` | `app.ico` path | platform | `tray-diamond.png` | **Partial** |
| Android launcher | `icon_512.png` class | N/A | N/A | app icon pipeline | **Unverified live** |
| Installer wizard art | NSIS `modern-wizard.bmp` | Inno wizard | Inno | Inno / deb | **Unverified** |

### Installer / launcher icon sources (read-only)

| Product | Installer ICO | App / window icon | Notes |
| --- | --- | --- | --- |
| CFW 0.20.21 | NSIS `modern-wizard.bmp` | `static/icon.ico` `bd696c38…` | unpack reference |
| ClashElectron | `ClashElectron/installer.iss` → `app.ico` | `app/assets/app.ico` `928c0275…` | differs from CFW window ICO |
| ClashNative | `tools/installer.iss` `{#Icon}` | `app_icon.ico` **same SHA as Electron** `928c0275…` (2027-01-02) | edition packaging uses `{#Icon}` |
| ClashModern Win | `tools/installer.iss` `{#Icon}` | Flutter + `tray-diamond.png` (Linux) | Android `mipmap-*/ic_launcher*.png` |

## Master issue table (open / partial)

| ID | Track | Module | Status | Evidence | Minimal remaining work |
| --- | --- | --- | --- | --- | --- |
| A-01 | Icon | Electron tray ICO | **Partial** | Synced `tray_normal.ico` SHA `8a5ce65e…` = reference | Packaged default still `app.ico`; sync is opt-in local |
| A-02 | Icon | `useModeIcons` / painter | **Partial** | `resolveTrayIconPath` + `sync-cfw-tray-assets.ps1` | Run sync locally; no committed PNGs |
| A-03 | Icon | Modern/Linux/Android | **Partial** | `icon-inventory-20270102.json` (`tray-diamond` `88ccdb57…`, mipmaps present) | vs CFW `logo_reverse_32` not diffed live |
| B-01 | Proxy | Subscription redirect | **Fixed** | `profiles.go`, `fetch.rs` tests | — |
| B-02 | Proxy | IDNA URLs | **Fixed (this turn)** | `normalizeSubscriptionURL`, `normalize_subscription_url` | — |
| B-03 | Proxy | subconverter token | **Fixed (this turn)** | Electron already; Go/Rust rotate token | ship `pref.toml` with token in tests assets |
| B-04 | Proxy | subconverter convert RPC Native/Modern | **Fixed** | RPC + Profiles **Convert** UI (Electron/Native/Modern) | needs subconverter assets at runtime |
| B-05 | Proxy | WIN/TUN/service E2E | **Partial** | CDP smoke + HKCU IE settings unchanged + `SYSPROXY_SKIP` isolated | No TUN/service mode E2E |
| C-01 | Time | Modern scheduled refresh | **Fixed** | `run_due_refreshes` + ticker | UI idle poll only |
| C-02 | Time | Electron auto-refresh cron | **Fixed** | `profile-cron.ts` + 60s ticker, mtime interval | npm test |
| C-03 | Time | cron TZ | **Fixed** | `cronx` Local + tests | — |

## Test results (this audit)

| Gate | Result |
| --- | --- |
| `ClashElectron/app` `npm test` | **65/65** |
| `ClashNative/bridge` `go test ./...` (Windows bundled Go) | **ok** (re-run 2027-01-02) |
| `ClashNative/bridge` `go test ./...` (WSL) | **ok** (earlier) |
| `clashmodern_core` `fetch_blocks_redirect` | **ok** (WSL + Win) |
| `clashmodern_core` `cronx` | **8/8** (Win re-check 2027-01-02) |
| `clashmodern_core` `subsconv` | **5/5** (WSL) |
| `clashmodern_core` `protocol` | **5/5** (Win bundled Rust) |
| `ClashModern/app` `protocol_test.dart` | **4/4** (registry includes `profiles-convert-download`) |
| `clashmodern_core` `refresh_schedule` | **2/2** (Win) |
| `clashmodern_core` `cargo test -p clashmodern_core --locked` | **178/178** (Win, after fetch hop fix) |
| `ClashElectron/app` `npm run typecheck` | **ok** (2027-01-02) |
| `ClashElectron/service` `cargo test --locked` | **4/4** (Win) |
| Local `tray_normal.ico` vs CFW unpack | **SHA256 match** after `sync-cfw-tray-assets.ps1` |
| `tools/probe-cfw-main-tray.ps1` | see run output in ledger note |
| `ClashNative/bridge` `go vet ./...` | **ok** (Win) |
| `ClashNative/desktop` `flutter analyze` | **1 warning** (pre-existing `unused_local_variable`) |
| `ClashModern/app` `flutter test` `tun_gate` + `tray_clicks` | **3/3** (build-tool Flutter 3.50.4) |
| `ClashNative/desktop` `flutter test` `tun_gate` + `tray_clicks` | **3/3** |
| WIN tray UIA / screenshots | **Partial** — CDP reports `toolTip`, `leftClick:toggle`, `doubleClick:show`; UIA scan `trayUiaCount:0` (overflow/silent tray) |
| `tools/probe-electron-cdp.ps1` proxy smoke | **pass** | `connected:true`, `GET /proxies`, `ipcBlocked:true`, `hkcuUnchanged:true` on polluted host |
| `tools/audit-icon-inventory.ps1` | **pass** | SHA table → `docs/test/icon-inventory-20270102.json` (repo assets; CFW unpack paths absent) |
| Linux/Android installer icons live | **Partial** | Android mipmaps hashed on disk; no emulator/installer run |

## B) Proxy chain vs `docs/test-report.md`

| `test-report.md` claim | Audit action | Result |
| --- | --- | --- |
| 2027.01.003 docs “本轮未重跑” | Re-run unit gates for touched paths (Electron npm, bridge Go, Modern cron/fetch) | **Partial** — no full E2E |
| Archived WIN E2E proxy/TUN | Code review: redirect SSRF, IPC allowlist, TUN service latch, syproxy lifecycle | **Fixed in branch**; **not** re-smoked on host |
| subconverter external discovery | Matches `CFW_SUBCONVERTER_DIR` / bundle parity across 3 products | **Token rotation** on all three (`bdefeb3`, `b0c14df`, Electron) |
| Shared subscription catalog | Profile refresh + cron + mtime aligned Electron/Native/Modern | **Electron cron** added this session |

### B) `docs/test/proxy-timeout-diag.md` (code + read-only host)

| Diagnostic row | Verified on branch | Evidence |
| --- | --- | --- |
| Electron delay HTTP scales `?timeout=` | Yes | `mihomo.ts` `mihomoRequestTimeoutMs` + `core.test.ts` |
| Electron Mihomo IPC surface restricted | Yes | `assertAllowedMihomoIpc` tests |
| Native/Modern engine 12 s / delay 65 s | Yes | `bridge/core.go` 12s/65s; `engine.rs` ureq 12s/65s (2027-01-02) |
| Subscription fetch SSRF on redirect | Yes | `go test`, `fetch_blocks_redirect` |
| Subconverter probe ~800 ms | Unchanged | three products |
| `tools/diagnose-proxy-timeout.ps1` | Run 2027-01-02 | CFW* services **absent** on host; read-only exit 0 |

## Pause / confirm

- Do **not** commit CFW unpacked `app.asar` or proprietary ICO/PNG into release assets without explicit approval.
- System-wide writes (installer, registry beyond user HKCU) remain out of scope.

## Goal completion gate (original objective — not all green)

| Requirement | Met? | Blocker |
| --- | --- | --- |
| A full matrix with **live** installer/Android/Linux evidence | No | Static inventory JSON; no emulator/installer smoke |
| B vs `test-report.md` **verified** E2E | No | Isolated CDP/HKCU done; **service-mode TUN** not E2E |
| C time parsing fixed + tested | Yes (unit) | — |
| Master table + ledger + tests documented | Yes | This file |
| Atomic commits after tests | Yes | local `main`; push/sign out of scope |

## Formal delivery acceptance (2027-01-02)

Per owner sign-off: **audit report + runnable test gates** is the delivery; **do not** claim three-track full E2E verified. See [goal-audit-closeout-20270102.md](goal-audit-closeout-20270102.md) for P-01 policy, P-05/P-07 evidence paths, VM checklist, and local tag `audit/goal-audit-20270102`.

**Probe rerun (2027-01-02):** `tools/probe-cfw-main-tray.ps1` — hits `setToolTip`, `popUpContextMenu`, `tray_normal.ico`, left-click `function S` show/restore only, tooltip `"Clash for Windows"`.

## Unverified / pending (explicit)

| ID | Track | Item | Why still open |
| --- | --- | --- | --- |
| P-01 | A | Ship CFW tray/mode PNGs in release tree | **Closed (policy):** inventory only; no installer icon swap |
| P-02 | A | Installer wizard bitmap parity | No Inno/NSIS execute |
| P-03 | A | Android launcher on device | Hashed mipmaps only |
| P-04 | B | Service-mode TUN enable E2E | No isolated harness for SCM + Wintun |
| P-05 | B | Profiles convert **live** smoke | UI wired; not E2E-tested with external subconverter zip |
| P-06 | B | `test-report.md` archived WIN E2E | Superseded by unit + `probe-electron-cdp.ps1` partial |
| P-07 | A | Tray pixel / UIA capture | PrintWindow/UIA blocked in docs |