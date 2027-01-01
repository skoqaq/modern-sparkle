# Electron IPC hardening: trust boundary and blast radius

Scope: `ClashElectron/app` (Classic / MIUIX). Phase 1 (sender trust) plus the
phase 2 layers described here. Implementation: `src/main/ipc-trust.ts`,
`src/main/index.ts` (`registerIpc`), `src/preload/index.ts`,
`src/shared/ipc.ts`.

## Layer model

| Layer | Mechanism | Where |
| :--- | :--- | :--- |
| 1. Channel allowlist | Preload only invokes `cfw:*` channels in `INVOKE_CHANNELS`; events limited to `snapshotChanged`/`protocolInstall`. Dual parameter validation (preload + main). | `preload/index.ts`, `shared/ipc.ts` |
| 2. Sender trust | Every `ipcMain.handle` goes through `createTrustedIpcHandler`: sender must be the trusted main window's `webContents`, main frame only (no subframes), exact app URL (prod: resolved `file:` path of `renderer/index.html`; dev: exact `VITE_DEV_SERVER_URL` origin). Rejections logged as `IPC_REJECTED` without credentials. | `main/ipc-trust.ts`, `main/index.ts` |
| 3. Navigation isolation | `will-navigate` / `will-frame-navigate` restricted to app URLs, `will-attach-webview` denied, `setWindowOpenHandler` denies popups (opens http(s) externally), `contextIsolation: true`, `sandbox: true`, `nodeIntegration: false`. | `main/index.ts` (`createWindow`) |
| 4. CSP | Header CSP injected via `session.onHeadersReceived` for every response (strips upstream CSP headers); static meta CSP in `index.html` keeps only `'self'` + `127.0.0.1:*` (http/ws) for the local Mihomo controller. **No `localhost:*` exception remains at the meta level.** | `main/ipc-trust.ts` (`buildContentSecurityPolicy`), `index.html` |
| 5. Privilege tiers | Elevated handlers: per-channel fixed-window rate limit (8 / 15 s). Critical handlers: tighter rate limit (3 / 30 s) **plus a native main-process confirm dialog**. | `main/ipc-trust.ts` (`createRateLimiter`, `createPrivilegeGate`), `main/index.ts` |

## Privilege classification

**Critical** (native confirm dialog + 3/30 s rate limit; arguments validated
before the dialog appears):

| Channel | Rationale |
| :--- | :--- |
| `cfw:service-action` (`install` / `reinstall` / `uninstall`) | Runs elevated maintenance, changes SCM state. `start`/`stop` stay elevated. |
| `cfw:tap-action` (`install`) | Elevated driver/adapter install. `remove` stays elevated. |
| `cfw:core-update` | Replaces the core binary (download + activate, rollback on failure). |
| `cfw:core-rollback` | Swaps the core binary. |
| `cfw:controller-update` | Re-points the external controller and rewrites the controller secret. |

**Elevated** (rate limit + audit; sender trust unchanged):

`cfw:app-quit`, `cfw:app-relaunch`, `cfw:core-restart`, `cfw:settings-reset`,
`cfw:profiles-delete`, `cfw:profiles-write`, `cfw:profiles-import-path`,
`cfw:firewall-toggle`, `cfw:open-external`, `cfw:open-terminal`,
`cfw:open-loopback`, `cfw:backup-import` (the native file picker in the
import flow is itself human interaction), plus the non-critical branches of
`cfw:service-action` and `cfw:tap-action` listed above.

**Standard** (sender trust only): everything else, including all read-only
handlers and ordinary profile management.

Rate-limit and confirmation refusals throw before the handler body runs (no
partial side effects) and are logged as `IPC_RATELIMITED` / `IPC_REFUSED` in
`logs/app.log`; critical executions are audited as `IPC_AUDIT`.

Why not a one-time user-gesture token? Electron exposes no public API for the
main process to verify "recent trusted input" on a webContents, and main-side
dialogs achieve the same human-in-the-loop property with less protocol to get
wrong. If a gesture-proof API lands, the `confirm` hook in
`createPrivilegeGate` is the seam to swap in.

## Bypass audit (phase 2 re-verification)

- `ipcMain.handle` exists at exactly one site: inside `createTrustedIpcHandler`.
  All registrations in `registerIpc()` use it.
- No `ipcMain.on` / `ipcMain.once` listeners exist anywhere in `src/main/**`
  (checked `index.ts`, `mihomo.ts`, `service.ts`, `subconverter.ts`,
  `sysproxy.ts`, `backup.ts`, `profiles.ts`, `tray.ts`, `pac.ts`,
  `js-sandbox*.ts`).
- No `executeJavaScript`, no `loadURL` outside the `--ipc-selftest` test hook,
  no `webview` attachment.
- `webContents.send` fires only at the trusted `mainWindow` (`snapshotChanged`,
  `protocolInstall`), i.e. main→renderer; a renderer cannot subscribe from a
  foreign context because preload event channels are whitelisted and the
  renderer process itself cannot touch `ipcMain`.
- `js-sandbox-runner.cjs` runs user mixin/parser JS in a disposable child
  process with `ELECTRON_RUN_AS_NODE=1` and a sanitized environment; it never
  registers IPC and never receives the main process's privileged state.

## Compromised-renderer boundary

Assume the trusted renderer is fully XSS-compromised (arbitrary JS in the main
frame with `window.cfw` available). What it gets:

- **Can**: read the full snapshot/settings/catalog; read/write profile YAML
  bodies (subject to size limits); download subscriptions from any
  http(s) URL; make allowlisted Mihomo REST calls (`assertAllowedMihomoIpc`);
  trigger elevated actions within rate limits (core restart, profile delete,
  backup import, open terminal/external URL); change most settings.
- **Cannot** (blocked at layer 2): any IPC from a context that is not the
  trusted main window main frame at the app URL — other windows, iframes,
  devtools, or a re-navigation to foreign content (navigation itself is
  blocked at layer 3).
- **Cannot** (blocked at layer 5) without a human pressing Continue in the
  native dialog: install/uninstall the Windows service, install the TAP
  adapter, replace or roll back the core binary, re-point the controller.
  Rate limits also prevent scripting bulk destructive loops (e.g. mass
  profile deletion, repeated core restarts, quit/relaunch churn).
- **Cannot** escape the renderer process: no Node in renderer (sandbox),
  webview blocked, popups denied, CSP without unsafe-eval/remote scripts.
- **Cannot** reach `localhost:*` endpoints from injected content: the meta
  CSP no longer allows it, and the production header CSP enforces
  `'self'` + `127.0.0.1:*` only.

Remaining blast radius after full compromise is essentially: manipulate proxy
configuration within what Mihomo's authenticated local API already allows,
read/write profile files in the clash home, exfiltrate profile/subscription
data via subscription downloads or external URL opens (user sees a browser
open), and nuisance actions capped by rate limits. Secret material: the
renderer deliberately receives the controller secret (`getControllerInfo`,
needed to open authenticated direct websockets to the local controller), so a
compromised renderer can talk to the controller like the app itself does.
That secret only authenticates a loopback-bound controller; non-loopback
controller addresses require an explicitly configured secret and remain
user-controlled via the critical-gated `controllerUpdate`. Settings patches
explicitly reject overwriting `secret` through `cfw:settings-patch`.

## Renderer bridge convergence

`window.cfw` remains the frozen full-capability flat bridge for backwards
compatibility. `window.cfwCap` (`readonly` / `profile` / `privileged`
namespaces, also frozen) exposes the same functions grouped by capability;
new renderer code should use it so a later phase can shrink the flat surface
without touching call sites. Renderer usage audit (phase 2): every flat
method is used by the renderer except `coreUpdateGeo`, `getTrayStatus`, and
`firewallStatus`; `getTrayStatus`/`windowControl`/`getSnapshot` are also used
by external CDP probe tooling (`tools/probe-electron-cdp.ps1`) and must not be
removed from the flat bridge yet.

## Runtime verification

`tools/probe-ipc-hardening.ps1` launches the real Electron app (isolated
`--home`, temp `--user-data-dir`, CDP port) and asserts: a main-frame IPC call
succeeds, a foreign-origin window (same preload, `about:blank`, created via
the `--ipc-selftest` hook) gets its IPC rejected with `IPC_REJECTED` in
`logs/app.log`, the production response carries the header CSP, and the meta
CSP contains no `localhost` exception.
