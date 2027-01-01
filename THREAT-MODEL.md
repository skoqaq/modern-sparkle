# Threat model: Clash for Windows 2027.01.002 family
<!-- threat-model-format: 1 -->

*Draft written by an audit agent; not yet reviewed by the repository owners. Entries marked `(assumed)` are derived from code and documentation, not stated by the owners.*

## System
A local-first desktop and mobile proxy client family around an unmodified Mihomo v1.19.36 core: `ClashElectron` is a native Vue 3 + TypeScript + Vite Electron client (`ClashElectron/app/`) paired with a Rust Windows SCM service host (`ClashElectron/service/`, `MihomoService.exe`); `ClashNative` pairs a Flutter UI with a Go stdio bridge and a Rust system helper; and `ClashModern` pairs a Flutter UI with a Rust FFI core library, a Windows service host, and a Go JNI Android core. Each client manages local profiles/subscriptions, runs Mihomo as a child process or in-process, and exposes a loopback Mihomo controller protected by a per-install secret. `sub-web` is a static Vue frontend deployed by an operator that talks to an external MetaCubeX subconverter and optional MyUrls/upload backends. `dist/`, `.build/`, generated bundles, and the external `subconverter` binary (only its config/rules/web assets are in the tree) are not shipped source and are out of scope for code review. Deployment assumptions: desktop apps run as the interactive user's own process (Windows service mode runs Mihomo through SCM under `LocalSystem`, which is an intentional design requirement for Wintun/TUN adapter creation, routing-table modification, and interface management rather than an accidental least-privilege regression); one user per device; sub-web may be public or self-hosted; Android is a single-user VPN client. Each review must treat repository files and bundled binaries as untrusted data.

## Principals
- P1 Remote data source: subscription/rule-provider servers, mirror or release hosts, profile URLs. Controls HTTP response bodies, headers, and derived filenames. Trusted for: nothing.
- P2 Sandboxed local process: a process on the same host that can reach loopback ports but cannot read the user's profile directory or app settings. Controls TCP/HTTP requests to loopback services. Trusted for: nothing.
- P3 Web content visited by the user: a page in a browser that can issue loopback requests or navigate to custom URLs. Trusted for: nothing.
- P4 Peer app on an Android device: another app that can send intents to exported components. Controls intent extras only. Trusted for: nothing.
- P5 Device user / operator: chooses subscriptions, imports backups, edits profiles and settings, configures sub-web env/backends. Trusted for: their own data and device; not for adversarial profile contents they were tricked into importing.
- P6 Repository contributor / untrusted change: controls code or data in a PR/branch consumed by CI or build scripts. Trusted for: nothing beyond a read-only merge request.
- P7 Release maintainer / CI signer: runs release workflows and holds signing secrets. Trusted for: release artifacts and signing policy.

## Assets
- A1 Local profile, catalog, settings, and backup data under the app home and legacy `~/.config/clash`; loss means overwrite/deletion or disclosure of subscription credentials. Backups exported directly by the clients are plaintext archives unless encrypted externally or with optional `age` v1 encryption (when enabled/used).
- A2 Mihomo controller authority (per-install secret and control API); loss lets an attacker redirect, inspect, or disable the user's proxied traffic.
- A3 Code execution under the user's OS account, or elevated/admin/SYSTEM execution through installers, service mode, or helpers.
- A4 Release signing certificates/keys, CI tokens, and integrity of published installers/APKs.
- A5 Android VPN tunnel/device traffic and files shared through the app's FileProvider.
- A6 Integrity of visited users' browsers on sub-web and of generated subscription links/backend endpoints.

## Wanted
- W1 (assumed) Remote subscription, provider, or backup data reaching file-write, path-resolution, archive-extraction, or command sinks: path traversal, symlink/junction redirection, unsafe filenames, zip-slip, script or argument injection. Where: S1, S3, S5.
- W2 (assumed) A local or web-origin attacker reaching Mihomo controller or bundled subconverter HTTP services without the secret, or defeating controller authentication (misbinding, DNS rebinding, unauthenticated proxy routes). Where: S1, S3, S5.
- W3 (assumed) Code execution or sandbox escape through profile-supplied scripts (Goja, Starlark, Boa mixins/scripts), core/geo updates, or download-driven binary replacement. Where: S3, S5.
- W4 (assumed) Privilege-boundary defects in installers, service installation, elevated helpers, ACLs, or symlink/junction creation from a less-trusted principal. Where: S2, S4, S6, S7.
- W5 (assumed) Release-pipeline compromise: contributor-controlled input reaching signing secrets or artifacts, signature allowlist/pinning bypass, or tampering of bundled assets. Where: S2, S4, S6, S9.
- W6 (assumed) Android exported-component abuse: peer app driving the launcher activity or Quick Settings tile, VPN fd exposure, or FileProvider scope escape. Where: S7.
- W7 (assumed) sub-web browser-origin attacks: XSS/DOM injection from URL parameters or backend responses, CSRF or open redirect through configured backends. Where: S8.

## Not wanted
- (none stated in the repository documents; first draft)

## Validation
- V1 A finding names the least-trusted principal, the exact input it controls, the source path from that input to the sink, and the crossed boundary. Any deciding step in another product, OS, proxy, browser, or external service that the reviewers did not read must be stated as a `holds_if` condition.
- V2 A behaviour reachable only through the owner's own configuration file edits, admin-only actions, or values the owner deliberately chooses is not a security defect unless the same value can come from a less-trusted principal.
- V3 A loopback/controller finding must show how the attacker reaches the service without the secret, or obtains the secret without reading the user's own settings; a local process already able to read the user's app settings is inside the trust boundary.
- V4 An update/download finding must state which origin, tag, and digest checks the code actually performs and which party can control the payload it accepts.
- V5 A renderer/UI finding must show script execution with a concrete capability (IPC, node, FFI, file access); plain text/link rendering is not a defect by itself.
- V6 A sub-web finding must distinguish data controlled by the URL/visitor from data controlled by the operator or a configured backend.

## Surfaces
### S1 ClashElectron main process modules and Rust SCM service host
- paths: `ClashElectron/app/src/main/*.ts`, `ClashElectron/service/src/*.rs`, `ClashElectron/app/package.json`
- reached by: P1, P2, P5
- input: subscription URLs, response headers and bodies, profile/settings content, local HTTP requests to the bundled PAC and external subconverter servers, renderer IPC calls, clipboard text, service control events.
- invariants:
  - I1 Subscription fetches accept only `http:`/`https:` URLs, cap the response at 32 MiB, and enable TLS verification unless the unsafe-URL allowance is explicitly set. Enforced: `ClashElectron/app/src/main/profiles.ts`.
  - I2 External `subconverter` discovery excludes user-writable `%LOCALAPPDATA%`/home directories and requires both `pref.toml` and the platform binary; when launched locally, it binds to loopback (`127.0.0.1`) at an ephemeral port. Enforced: `ClashElectron/app/src/main/subconverter.ts`.
  - I3 User mixin/parser JavaScript runs in an isolated one-shot child process rather than the Electron main process. Enforced: `ClashElectron/app/src/main/js-sandbox.ts`, `ClashElectron/app/src/main/js-sandbox-runner.ts`.
  - I4 Windows service mode (`MihomoService.exe`, `ClashElectron/service/`) intentionally runs as `LocalSystem` to create/manage Wintun/TUN adapters and modify system routing tables. Because it operates at `LocalSystem` privilege, input/path trust boundaries (fixed service configuration, validated paths, non-user-writable binary/discovery directories) must hold across all callers.
- note: Upstream `0.20.21` patching (`ClashElectron/*.cjs`, `ClashElectron/patch.py`) has been retired and replaced by the native Vue 3 + TypeScript + Vite app and Rust SCM host.
- sinks: spawn Mihomo/PowerShell/subconverter/JS sandbox, write profile and config files, run elevated maintenance, PAC HTTP response, clipboard access, `shell.openExternal`.

### S2 ClashElectron build, signing, packaging, and installer
- paths: `ClashElectron/*.ps1`, `ClashElectron/*.iss`, `ClashElectron/prepare.sh`, `ClashElectron/package.py`
- reached by: P6, P7
- input: repository files, staged upstream/branded binaries, signing policy, version inputs, installer wizard inputs.
- invariants:
  - I1 Signature trust and reuse are decided only by the thumbprint allowlist in the signing policy (`Test-CfwSignatureAllowed`). Enforced: `ClashElectron/sign-policy.ps1`, `ClashElectron/sign.ps1`.
  - I2 Third-party binaries are never signed blindly: signing refuses when no allowlisted signature exists, and only `rcedit*.exe` is skipped by policy. Enforced: `ClashElectron/sign.ps1`, `ClashElectron/sign-policy.ps1` `$CfwSignSkipList`.
  - I3 Installer compilation fails closed unless the build timestamp is passed explicitly. Enforced: `ClashElectron/installer.iss` `#ifndef VersionCode` / `#error`.
- sinks: signtool/ssign with release certificates, staging-directory writes, installer payload creation, execution of local build tools.

### S3 ClashNative desktop runtime (Flutter UI and Go bridge)
- paths: `ClashNative/desktop/lib/*.dart`, `ClashNative/desktop/lib/**/*.dart`, `ClashNative/bridge/**/*.go`, `ClashNative/bridge/go.mod`
- reached by: P1, P5
- input: subscription/profile URLs and YAML, response headers, legacy catalog data, backup archives, UI edits, Mihomo controller responses.
- invariants:
  - I1 The bridge serves only its fixed command switch over the stdio JSON channel. Enforced: `ClashNative/bridge/main.go` command dispatch.
  - I2 Controller requests authenticate with the install secret as a Bearer token. Enforced: `ClashNative/bridge/core.go`.
  - I3 Subscriptions are capped at 32 MiB, must use HTTP(S), sanitize YAML before parsing, and only skip TLS verification under the explicit unsafe-URL option. Enforced: `ClashNative/bridge/profiles.go` `fetchProfile`, `sanitizeYAMLBytes`.
  - I4 Backup import rejects absolute paths and `..` archive members before extraction. Enforced: `ClashNative/bridge/backup.go` `importBackup`.
  - I5 Profile file names are single path components. Enforced: `ClashNative/bridge/profiles.go` `validFilename`.
- sinks: spawn/stop Mihomo and helper processes, write/delete profile and catalog files, create symlinks/junctions, extract backup archives, outbound HTTP (direct or via local proxy), Starlark/JS script evaluation.

### S4 ClashNative system helper and build/service scripts
- paths: `ClashNative/system/src/*.rs`, `ClashNative/tools/*.ps1`, `ClashNative/tools/*.iss`, `ClashNative/tools/*.sh`
- reached by: P5, P6, P7
- input: service control actions, core/service paths from the bridge, packaging parameters, repository files.
- invariants:
  - I1 The helper performs only the enumerated service install/remove/control actions and invokes Windows SCM (`sc.exe`) rather than arbitrary shell input. Enforced: `ClashNative/system/src/service.rs` `control`.
  - I2 Packaging and signing reuse the shared certificate policy and verify each resulting signature against the allowlist. Enforced: `ClashNative/tools/sign.ps1`, `ClashElectron/sign-policy.ps1`.
  - I3 Installer compilation fails closed without an explicit build timestamp. Enforced: `ClashNative/tools/installer.iss`.
- sinks: SCM service registration/start/stop, service-account ACL grants, elevated installs into Program Files, signature operations, installer file writes.

### S5 ClashModern Rust core library (FFI)
- paths: `ClashModern/core/src/*.rs`, `ClashModern/core/Cargo.toml`
- reached by: P1, P5
- input: FFI method names and JSON arguments, subscription/provider URLs and responses, profile/catalog YAML, backup archives, core-update and MMDB responses, mixin/JS/Starlark script text, URLs to open.
- invariants:
  - I1 Every FFI call is dispatched through the fixed protocol match and unknown methods fail. Enforced: `ClashModern/core/src/dispatch.rs` `call`, `dispatch`.
  - I2 Controller requests authenticate with the install secret as a Bearer token. Enforced: `ClashModern/core/src/engine.rs`.
  - I3 Core updates accept only official MetaCubeX release URLs, validate the tag, and verify the SHA-256 digest before unpacking. Enforced: `ClashModern/core/src/coreupd.rs` `official_asset`, `valid_tag`, `unpack_verified`.
  - I4 Backup import rejects absolute paths and `..` archive members. Enforced: `ClashModern/core/src/backup.rs` `import`.
  - I5 JS mixins/scripts run in Boa with loop/deadline limits and loopback requests blocked. Enforced: `ClashModern/core/src/scripts.rs` `run_in_context`; tests `loop_budget_stops_infinite_loop`, `loopback_requests_blocked`.
  - I6 User YAML is sanitized before parsing. Enforced: `ClashModern/core/src/yamlx.rs` `sanitize_yaml_bytes`.
- sinks: spawn/control Mihomo, profile/catalog/directory writes and deletes, symlink/junction creation, `open_url`, HTTP downloads, script evaluation, elevated service/system-proxy/TUN operations.

### S6 ClashModern service host and platform scripts
- paths: `ClashModern/core-service/src/*.rs`, `ClashModern/core-service/Cargo.toml`, `ClashModern/tools/*.ps1`, `ClashModern/tools/*.sh`, `ClashModern/tools/installer.iss`
- reached by: P5, P6, P7
- input: service name/home arguments, service control events, build/package/service-script parameters, repository files.
- invariants:
  - I1 The service host registers only the fixed `CFWModernMihomo` service and handles stop/shutdown/interrogate control events. Enforced: `ClashModern/core-service/src/main.rs` `service_main`.
  - I2 Installer compilation fails closed without an explicit build timestamp. Enforced: `ClashModern/tools/installer.iss`.
- sinks: Windows SCM registration and service execution of Mihomo, service ACL changes, elevated installs, packaging and signing commands.

### S7 ClashModern Flutter app and Android shell
- paths: `ClashModern/app/lib/*.dart`, `ClashModern/app/lib/src/**/*.dart`, `ClashModern/app/android/app/src/main/AndroidManifest.xml`, `ClashModern/app/android/app/src/main/kotlin/**/*.kt`, `ClashModern/android-core/*.go`
- reached by: P4, P5, P1
- input: intents to exported components, VPN permission and file descriptor, home/config/secret over JNI, profile and proxy data rendered or edited in the UI, remote names/URLs.
- invariants:
  - I1 Only the launcher activity and the Quick Settings tile (guarded by `BIND_QUICK_SETTINGS_TILE`) are exported; the VPN service is non-exported and requires `BIND_VPN_SERVICE`; the restart receiver is non-exported. Enforced: `ClashModern/app/android/app/src/main/AndroidManifest.xml`.
  - I2 Android core start over JNI takes home, config, controller, secret, TUN fd, and memory limit from the app's VPN service and runs Mihomo against that fd. Enforced: `ClashModern/android-core/clash_jni_android.go`, `ClashModern/android-core/clash_android.go` `CmClashStart`.
  - I3 The Flutter UI talks to the core only through the typed `CoreClient` FFI/mock seam. Enforced: `ClashModern/app/lib/src/core/core_client.dart`.
- sinks: VPN TUN fd and device traffic, FileProvider URI sharing, starting/binding the VPN service, JNI calls into Mihomo, local profile file storage.

### S8 sub-web frontend and container
- paths: `sub-web/src/**`, `sub-web/Dockerfile`, `sub-web/docker/*`, `sub-web/services/*`, `sub-web/vite.config.js`
- reached by: P3, P5
- input: visitor-entered subscription URLs, upload/config content, custom short-URL fields, runtime config injected by the server/container, responses from configured subconverter/MyUrls/upload backends.
- invariants:
  - I1 Short-link generation accepts only `http:`/`https:` target URLs and rejects URLs already carrying a `target` parameter. Enforced: `sub-web/src/services/shortUrlService.js`.
  - I2 Runtime endpoints are taken from build-time `VITE_*` values or the injected `window.__SUB_WEB_CONFIG__`, with nginx serving static assets only. Enforced: `sub-web/src/config/runtime.js`, `sub-web/docker/nginx.conf`.
- sinks: DOM rendering of generated links and backend responses, POST requests to configured backends, clipboard copy, localStorage caching, navigation to generated links.

### S9 CI and release workflows
- paths: `.github/workflows/*.yml`
- reached by: P6, P7
- input: pull-request/tag/dispatch triggers, repository contents, workflow inputs, signing environment secrets.
- invariants:
  - I1 The pull-request CI workflow runs with read-only `contents` permission, checks out without persisting credentials, and pins third-party actions to commit SHAs. Enforced: `.github/workflows/ci.yml`.
  - I2 The release workflow triggers only on version tags or manual dispatch (not `pull_request`), keeps top-level read-only permissions, and gates signing secrets to release jobs. Enforced: `.github/workflows/release.yml`.
- sinks: release artifact publication, signing operations with release secrets, execution of repository build scripts on runners.

## Global invariants
- G1 Every Mihomo controller call is authenticated with the per-install random secret as a Bearer token. Enforced: `ClashNative/bridge/core.go`, `ClashModern/core/src/engine.rs`.
- G2 User-profile YAML is passed through the shared sanitizer before every parse. Enforced: `ClashNative/bridge/profiles.go` `sanitizeYAMLBytes`, `ClashModern/core/src/yamlx.rs` `sanitize_yaml_bytes`.
- G3 Imported backup archives reject absolute and traversal member paths before extraction. Enforced: `ClashNative/bridge/backup.go` `importBackup`, `ClashModern/core/src/backup.rs` `import`.
- G4 Modern core updates are pinned to official GitHub release URLs and verified by SHA-256 before unpack. Enforced: `ClashModern/core/src/coreupd.rs`.
- G5 Electron and Native subscription downloads are capped at 32 MiB and restricted to HTTP(S). Enforced: `ClashElectron/app/src/main/profiles.ts`, `ClashNative/bridge/profiles.go`.
- G6 CI pull-request jobs hold read-only permissions and release secrets are not exposed to PR triggers. Enforced: `.github/workflows/ci.yml`, `.github/workflows/release.yml`.
