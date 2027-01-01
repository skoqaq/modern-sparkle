# CFW 0.20.21 installer reference (local unpack)

Proprietary upstream bundle used **only** for parity checks. Nothing under `.build/cfw-0.20.21-reference/` is redistributed or committed.

## Source

| Item | Path |
| --- | --- |
| Installer | Repo root `Clash.for.Windows.Setup.0.20.21.exe` (gitignored) |
| Unpack root | `.build/cfw-0.20.21-reference/` (gitignored) |

## Unpack steps (Windows)

```text
# 1) NSIS stub -> app-64.7z
7z x Clash.for.Windows.Setup.0.20.21.exe -o.build/cfw-0.20.21-reference/nsis-stub

# 2) Payload -> portable app tree
7z x .build/cfw-0.20.21-reference/nsis-stub/$PLUGINSDIR/app-64.7z -o.build/cfw-0.20.21-reference/app

# 3) app.asar -> readable sources (Node)
npx @electron/asar extract .build/cfw-0.20.21-reference/app/resources/app.asar .build/cfw-0.20.21-reference/app-asar
```

Automated string probe (after step 3): `pwsh -File tools/probe-cfw-main-tray.ps1`

Optional tray asset sync for **local** ClashElectron parity (gitignored, not committed):

```powershell
pwsh -File tools/sync-cfw-tray-assets.ps1
```

Copies `static/tray/win/*` into `ClashElectron/app/assets/cfw-tray-local/`. Enable **useModeIcons** in settings to prefer `on_*/off_*.png` overlays when present.

## Version / entry

- `app-asar/package.json`: **`clash_win` `0.20.21`**, `main`: `./dist/electron/main.js`
- PE: `app/Clash for Windows.exe` (~150 MiB)

## Icon / tray assets (in `app-asar/dist/electron/static/`)

| Role | Relative path | Notes |
| --- | --- | --- |
| App/window ICO | `icon.ico` | SHA-256 `bd696c38…` (differs from repo `ClashElectron/app.ico` `928c0275…`) |
| Win tray default | `tray/win/tray_normal.ico` (~44 KiB) | SHA-256 `8a5ce65e…` |
| Win tray alt | `tray/win/tray_reverse.ico` | System-proxy style alternate |
| Mode overlays (PNG) | `tray/win/on_{direct,global,rule,script}.png`, `off_*` | Used with tray painter / mode icons |
| In-app logos | `imgs/logo_64.png`, `logo_64_eyes.png`, `logo_reverse_32.png`, `icon_512.png` | General UI / frameless window |
| Tray UI chrome (PNG) | `imgs/tray-*.png` | status, proxy online/offline, traffic, text |

Installer wizard bitmap (NSIS): `nsis-stub/$PLUGINSDIR/modern-wizard.bmp`.

## Tray interaction (from `main.js`, 0.20.21)

| Event | Behavior |
| --- | --- |
| **Left click** (`function S`) | **Show only** on Windows: `isMinimized()` → `restore()`, else `show()`. Does **not** hide the window on second click. |
| **Right click** | `popUpContextMenu(Menu.buildFromTemplate(L()))` after async menu build |
| **Double click** | No listener found in `main.js` |
| **Tooltip** | Fixed `"Clash for Windows"` at tray create |

Platform tray image at create: `win32` → `tray_normal.ico`; `linux` → `logo_reverse_32.png`; `darwin` → templated `logo_64_eyes.png` 24×24.

Related settings keys present in bundle (minified names): `tray-click`, `tray-proxies-style`, `tray-proxies-icon`, `tray-script`, `tray-create-destroy`.

## Parity gaps vs ClashElectron (current)

| Topic | CFW 0.20.21 | ClashElectron |
| --- | --- | --- |
| Win tray ICO | `tray_normal.ico` + dynamic mode PNGs / painter | Static `app.ico` only |
| Left click | Show / restore | **Aligned:** `onTrayLeftClick` → `showOrCreateWindow` (hotkey/UI may still toggle) |
| Tooltip | `Clash for Windows` | **Aligned:** `CFW_TRAY_TOOLTIP` |
| Enhanced tray / `useModeIcons` | Implemented in `main.js` | Settings UI partial; main process not wired |

## Legal

Do not commit `app.asar` sources or installer binaries. Use this tree for read-only audits only.