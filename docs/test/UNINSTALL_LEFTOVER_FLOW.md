# Uninstall / upgrade leftover flow (dry-run)

Do **not** run this against the sleeping host's live MIUIX service or `C:\Program Files\Clash for Windows`. Use a VM snapshot.

## What Inno already deletes

| Product | AppId / service | `{app}` | Extra service dir | UninstallDelete |
| :--- | :--- | :--- | :--- | :--- |
| Classic / MIUIX | `CFWMihomoClassic` / `CFWMihomoMIUIX` | `{autopf}\ModernSparkle-{Edition}` | maintenance `MihomoService.exe` under `{app}` | empty `{app}`, `last-error.txt`, `MihomoService.xml`, staged mihomo |
| Native | `CFWNative` / `CFWNativeMihomo` | `{autopf}\ModernSparkle-Native` | `{commonpf64}\CFW Native Service` | empty `{app}`, empty service dir |
| Modern | `ClashModern` / `CFWModernMihomo` | `{autopf}\ModernSparkle` | `{commonpf64}\ClashModern Service` | empty `{app}\native`, `{app}`, service dir |

User data (`%APPDATA%\CFW Mihomo *`, `CFW Native`, `ClashModern`) is optional via `wizard-cleanup.iss`. Shared `~/.config/clash` profiles are kept.

## Dry-run on a workstation (no mutations)

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File tools/inventory-uninstall-leftovers.ps1
```

Writes `%TEMP%\opencode\uninstall-leftovers.json`. The script never calls `sc.exe`, never writes HKLM/HKCU, never `Remove-Item`.

## VM upgrade probe (mutating, not for this host)

`tools/run-install-upgrade-probe.ps1` seeds a legacy folder + uninstall key and runs a new setup. Requires admin and a snapshot. Whitelist: `CFW Mihomo Classic`, `CFW Mihomo MIUIX`, `CFW Native`, `ClashModern`. It refuses `Clash for Windows`.

## Expected leftovers after a clean uninstall (if user declined purge)

- `%APPDATA%\<DataFolder>` settings / cache
- HKCU Run value if ImagePath no longer matches (installer only deletes exact exe path)
- Shared catalog `~/.config/clash`
- Stale `CFW Mihomo *` / `ClashModern` dirs after rename to `ModernSparkle*`

## Night run

Inventory script generated. **Not executed** against this host (live `CFWMihomoMIUIX` documented in `docs/test/RUN_20270101.md`).
