# Goal audit — formal closeout (2027-01-02)

**Product owner decision:** accept delivery as **audit report + runnable test gates**, **not** “three-track fully verified E2E”. No push, sign, installer execution, registry/system-proxy/service writes, or shipping CFW proprietary icons into installers without separate legal/source approval.

## Delivery artifacts

| Artifact | Path |
| --- | --- |
| Master ledger + issue table + fix ledger F-01–F-22 | [goal-audit-20270102.md](goal-audit-20270102.md) |
| Icon SHA inventory (read-only) | [icon-inventory-20270102.json](icon-inventory-20270102.json) |
| `test-report.md` linkage (no full E2E pass claim) | [../test-report.md](../test-report.md) |
| Isolated Electron probe recipe | [electron-isolated-probe.md](electron-isolated-probe.md) |
| Evidence captures | [evidence/](evidence/) |

## Three-track gate (honest status)

| Track | Delivered | Not claimed |
| --- | --- | --- |
| **A** Icons / tray / interactivity | CFW `main.js` string probe; optional local `tray_normal.ico` SHA match; CDP `getTrayStatus` metadata; icon inventory JSON | Installer/Inno live run; Android on-device; Linux tray live; pixel-perfect screenshots; shipping CFW ICO/PNG in release tree (**P-01**) |
| **B** Proxy / subconverter / chain | Unit + isolated CDP smoke (HKCU unchanged, IPC allowlist, `mode:local`); `profiles-convert-download` RPC + UI on three products; redirect/IDNA/token fixes | Service-mode **TUN** WIN E2E (**P-04**); archived `test-report` WIN E2E (**P-06**) |
| **C** Time parsing | Electron cron + profile refresh tests; Modern `cronx` / `run_due_refreshes`; Native cron path | — (unit scope only) |

## P-item disposition (owner + agent)

| ID | Status | Owner / environment | Notes |
| --- | --- | --- | --- |
| **P-01** | **Closed (policy)** | sako | **Inventory/compare only**; keep Modern `tray-diamond`; do **not** replace installer/signed PE icons with CFW assets until legal/source review + explicit approval. Rollback = current `app.ico` / `app_icon.ico` SHAs in `icon-inventory-20270102.json`. |
| **P-02** | Open | Isolated VM | Inno/NSIS wizard bitmap parity; no execute on dev host. |
| **P-03** | Open | Android emulator/device | Mipmaps hashed only. |
| **P-04** | Open | **Isolated Windows VM**, admin, explicit auth | Service-mode TUN + Wintun; use ephemeral `--home`; see VM checklist below. |
| **P-05** | **Partial** | This host | [smoke-profiles-convert.ps1](../../tools/smoke-profiles-convert.ps1) — Go unit **PASS**; HTTP phase **SKIP** (no `subconverter.exe` in tree). Log: [evidence/p05-convert-smoke-20270102.txt](evidence/p05-convert-smoke-20270102.txt). |
| **P-06** | Open | Same as P-04 | Do not re-run legacy WIN E2E on polluted host (`ProxyEnable=1`). |
| **P-07** | **Partial** | This host | CDP tray metadata captured when probe relaxed; shell notify host flaky — [evidence/tray-cdp-probe-20270102.txt](evidence/tray-cdp-probe-20270102.txt). Use `-RelaxTrayShellCheck` for audit captures. |

## P-01 icon strategy (confirmed)

- **Modern:** retain `tray-diamond.png` / distinct `app_icon.ico` (`656f51b8…`).
- **Electron / Native:** shipped window/installer ICO **`928c0275…`** (shared); **≠** CFW reference `bd696c38…`.
- **CFW tray:** local-only sync via `tools/sync-cfw-tray-assets.ps1` → gitignored `cfw-tray-local/`; **not** default packaged tray.
- **To ship CFW-looking icons:** separate task — provenance, license, installer resign, user sign-off.

## P-05 command + result

```powershell
pwsh -File tools/smoke-profiles-convert.ps1
```

Result on 2027-01-02 closeout: `TestBuildSubconverterConvertURL`, `TestSubconverterFailureKeepsExistingFiles`, `TestSubconverterAssetDirExcludesUserWritablePaths` **PASS**; phase 2 skipped until `CFW_SUBCONVERTER_DIR` points at fetched `subconverter.exe` + `pref.toml`.

## P-07 command + result

```powershell
pwsh -File tools/probe-electron-cdp.ps1 -Port 19222 -RelaxTrayShellCheck
```

Strict mode (no switch) may fail if `Electron_NotifyIconHostWindow` is absent — environment/shell timing; CDP metadata remains the authoritative automated check for tooltip/overlay.

## VM / manual verification checklist (P-02–P-04, P-06)

1. Snapshot host proxy/registry; use **only** ephemeral `CFW_*_HOME` / `--home` / temp user-data.
2. Install **unsigned** portable build or `prepare.ps1 -SkipSign -NoInno` under VM (not on live CFW paths).
3. Install/start **CFW*Native/Modern** service; enable TUN only in service mode; capture logs — no production `~/.config/clash` mutation.
4. Optional: run `tools/probe-electron-cdp.ps1` inside VM after sync tray assets.
5. Android: emulator + `adb` only; never physical phone per `AGENTS.md`.

## Toolchain note (closeout host)

- Repo `.build-tool/` vendored SDKs; **`verify-build-tool.ps1`** PASS (`FAIL=0`) on closeout run.
- **MSVC / Android NDK** may be **deferred** on disk under repo `.build/msvc` / policy in `.build-tool/manifests/TOOLCHAIN-POLICY.md` (local WIP may differ from `main`); CI uses GitHub runners — **do not assume CI == laptop paths**.
- **Do not** migrate toolchains onto `C:\` without policy review.

## Local git anchor

After doc commit:

```powershell
git tag -a audit/goal-audit-20270102 -m "Goal audit report + test gates (not full E2E)"
```

Record `git rev-parse HEAD` in the table below when tagging.

**Uncommitted / out of scope for this tag:** user WIP under `.build-tool/manifests/TOOLCHAIN-POLICY.md`, packaging scripts — keep out of audit tag unless explicitly merged.

## Closeout test gates (2027-01-02)

| Gate | Result |
| --- | --- |
| `verify-build-tool.ps1` | **PASS** (FAIL=0) |
| `ClashElectron/app` `npm test` | **65/65** |
| `tools/smoke-profiles-convert.ps1` | **partial** (Go ok, no PE) |