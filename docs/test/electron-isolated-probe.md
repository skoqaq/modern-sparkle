# Electron isolated tray / proxy smoke (audit recipe)

Read-only intent: **no** live `~/.config/clash`, **no** `Program Files\Clash for Windows`, **no** installer execution, **no** system proxy/TUN writes.

## Prerequisites

1. `npm ci --prefix ClashElectron/app` and `npm --prefix ClashElectron/app run build`
2. Mihomo on disk for dev discovery, e.g. copy pinned binary to `.build/runtime/mihomo.exe` (see `resolveMihomoBinary` in `mihomo.ts`)
3. Runnable Electron **45.8.3** binary — either:
   - `pwsh -File ClashElectron/prepare.ps1 -SkipSign -NoInno` (portable `CFWMihomo-Classic.exe` + `data/`), or
   - `npx electron@45.8.3` with mirror if default download fails:
     `$env:ELECTRON_MIRROR = 'https://npmmirror.com/mirrors/electron/'`

## Isolated launch (dev tree)

```powershell
$home = Join-Path $env:TEMP "cfw-probe-home-$(New-Guid)"
$ud   = Join-Path $env:TEMP "cfw-probe-ud-$(New-Guid)"
New-Item -ItemType Directory -Force -Path (Join-Path $home 'profiles') | Out-Null
$env:CFW_CLASH_HOME = $home
$env:ELECTRON_MIRROR = 'https://npmmirror.com/mirrors/electron/'
npx electron@45.8.3 .\ClashElectron\app `
  --home=$home `
  --user-data-dir=$ud `
  --remote-debugging-port=19222 `
  --random-port
```

Verify CDP: `Invoke-WebRequest http://127.0.0.1:19222/json/version`

Tray assets (optional): `pwsh -File tools/sync-cfw-tray-assets.ps1` then enable **useModeIcons** in settings.

## Automated probe

```powershell
pwsh -File tools/probe-electron-cdp.ps1
```

## 2027-01-02 audit attempts

| Step | Result |
| --- | --- |
| `npm run build` (app) | ok |
| Staged `mihomo.exe` under `.build/runtime/` | ok (local only) |
| `npx electron@45.8.3 --version` (default CDN) | **failed** (`fetch failed`) |
| Same with `ELECTRON_MIRROR` npmmirror | **v45.8.3** |
| CDP `json/version` + renderer `index.html` | **ok** (`tools/probe-electron-cdp.ps1`) |
| CDP `window.cfw.getTrayStatus()` | **ok** — `iconPath` → `cfw-tray-local/tray/win/tray_normal.ico`, `created: true` |
| CDP proxy smoke (`GET /proxies`, IPC block) | **ok** — `probe-electron-cdp.ps1` fail-closed asserts |
| HKCU `Internet Settings` before/after probe | **ok** — unchanged even when host `ProxyEnable=1` |
| `syncSystemProxy` in `--home` probe | **skip OS writes** (`SYSPROXY_SKIP isolated home`) |
| Snapshot `mode` / `serviceState` | **ok** — `local` + `not_installed` (no live CFW service attach) |
| CDP tray overlay metadata | **ok** — `toolTip`, `leftClick:toggle`, `doubleClick:show` |
| Tray UIA name search | **partial** — `trayUiaCount:0` on host (may be overflow/hidden) |
| Tray PNG/ICO UI capture | **not run** (no BitBlt proof) |

Installer-only artifacts under `dist/ClashElectron/*.exe` were **not** executed (system install out of scope).