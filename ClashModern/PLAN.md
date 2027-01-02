# ClashModern Architecture, Design & Execution Plan

**Target Directory**: `D:\gerenxiangmu\clashforwindows\ClashModern\`
**Release Version**: `2027.01.001`
**Platforms**: Windows (`x64`), Linux (`amd64`), Android (`arm64-v8a`, `armeabi-v7a`, `x86_64`)
**Reference Baseline**: Clash for Windows `0.20.21`, `ClashElectron/` (Electron Classic/MIUIX), `ClashNative/` (Flutter + Go `cfw-bridge` + Rust `cfw-system`), `MetaCubeX/mihomo v1.19.36`, `MetaCubeX/subconverter v0.9.2`

---

## 1. Hard Constraints & Safety Boundaries

1. **Workspace Isolation**: All new source code, build scripts, tests, packaging artifacts, and product-local caches (`ClashModern/.build/`) reside inside `ClashModern/`; shared vendored toolchains live under `.build-tool/` per `.build-tool/manifests/TOOLCHAIN-POLICY.md`.
2. **Untouched Reference Trees**: `ClashElectron/`, `ClashNative/`, `subconverter/`, `sub-web/`, `AGENTS.md`, `handover.md`, and `mihomo v1.19.36` upstream core source remain completely unmodified.
3. **Live User CFW Protection**: Never stop, restart, signal, or read/write `C:\Program Files\Clash for Windows` (`Clash for Windows.exe` / `clash-win64.exe`) or `%USERPROFILE%\.config\clash` (specifically `C:\Users\Kare\.config\clash\profiles\1796993576388.yml`, verified SHA256 `8B708E54E9FFCCA60CBEF65E5D5211B53DA67A1D258022A6AEC28FDF6404542D`).
4. **Isolated Testing & Benchmark Protocol**: Every automated test, GUI check, and memory benchmark uses ephemeral `--home` / `CFW_MODERN_HOME` directories and dynamic `127.0.0.1:0` controller/mixed/upstream ports. Electron baseline benchmarking unpacks the installer with `innounp.exe` resolved via `--innounp` or `CFW_INNOUNP` into a temp directory with portable `data/` and `--user-data-dir=<temp>`, never overriding `USERPROFILE`/`APPDATA` or touching live CFW.
5. **External `subconverter` Convention**: `subconverter` is never bundled into desktop installers or Android APKs; it is auto-discovered at runtime using the repository search convention.
6. **PowerShell Compatibility**: Shipped end-user scripts (`service.ps1`, `general-windows.ps1`) target inbox Windows PowerShell 5.1 compatibility. Development/build scripts use PowerShell 7 (`pwsh.exe`) with UTF-8 without BOM and `PYTHONUTF8=1`.
7. **Desktop Window Bounds**: `850x610` initial size, `850x603` minimum size (matching CFW `0.20.21` and `ClashNative/desktop/lib/main.dart`).

---

## 2. Environment & Toolchain Audit

| Component | Verified Path / Version | Role in ClashModern |
|---|---|---|
| Windows Flutter SDK | `.build-tool/toolchains/flutter` (`3.50.4`, Dart `3.14.4`; legacy junction `ClashNative/.build/windows-toolchain/sdk/flutter`) | Shared UI & FFI compilation for Windows x64 and Android ABIs |
| Rust Toolchain | `.build-tool/toolchains/rust/{rustup,cargo}` (`rustc 1.101.0`; legacy junctions `ClashModern/.build/{rustup,cargo}`, `ClashNative/.build/windows-sdk/{rustup,cargo}`) + deferred `ClashNative/.build/msvc` | Compiles `clashmodern_core` (`cdylib`) and `clashmodern-service` for Win64 + Android targets (`aarch64`, `armv7`, `x86_64`) without `libclang`/`bindgen` |
| Windows Go Toolchain | `.build-tool/toolchains/go` (`go1.27.5`; legacy junction `ClashNative/.build/windows-sdk/go`) + product Go caches from `resolve-build-tool` | Compiles Android `android-core` (`libclash.so` wrapping unmodified `mihomo v1.19.36`) |
| JDK & ADB | `.build-tool/toolchains/jdk/zulu-25` (`25.0.5.1`; legacy junction `ClashModern/.build/jdk/zulu-25`) | Android Gradle Plugin 9.x compilation and device verification |
| Android SDK & NDK | `ClashModern/.build/android-sdk` (`platforms;android-37.0`, `build-tools;36.0.0`, `ndk;30.0.16248370`; deferred legacy-only) | Local NDK C/Rust cross-compilation (`ring`) and APK packaging |
| Inno Setup | `.build-tool/toolchains/inno/compiler/ISCC.exe` (`7.1.1`; legacy junction `.build/inno`) | Signed Windows x64 installer packaging |
| WSL Debian Linux | ext4 `LINUX_SDK_ROOT` / `~/.cache/cfw-linux-sdk` / `ClashNative/.build/linux-sdk` (Flutter `3.50.4`, Go `1.27.5`, `rustc 1.101.0`, `clang`, `cmake`, `ninja`, `libgtk-3-dev`, `libkeybinder-3.0-dev`, `fakeroot`; `webkit2gtk` is absent) | Linux `amd64` native build and `.deb` packaging |
| Mihomo Core | `.build-tool/components/windows/mihomo.exe` (legacy junction `ClashNative/.build/components/windows`), `ClashNative/.build/components/linux/mihomo` (`v1.19.36`) + `github.com/metacubex/mihomo@v1.19.36` | Unmodified proxy engine for Desktop binaries and Android `libclash.so` |

---

## 3. Tech Stack Selection & Comparative Rationale

### 3.1 Candidate Evaluation

| Dimension | Electron (`ClashElectron/` Baseline) | Tauri 2 (Rust + WebView) | Flutter + Go Bridge (`ClashNative/` Baseline) | **ClashModern: Flutter 3.50.4 + Consolidated Rust FFI (`clashmodern_core`) + Mihomo `v1.19.36`** |
|---|---|---|---|---|
| **Cross-Platform Coverage** | Windows/Linux only (no Android) | Windows/Linux/Android (WebView2/WebKitGTK/Android WebView) | Windows/Linux only (no Android core/VPN bridge) | **Windows x64, Linux amd64, Android (`arm64-v8a`, `armeabi-v7a`, `x86_64`)** |
| **Toolchain Readiness** | Node + WSL | Blocked on WSL (`webkit2gtk-4.1` absent) | Flutter/Go/Rust vendored | **100% self-contained in local/vendored toolchains; zero system `apt` changes** |
| **Desktop Idle Processes** | 5-7 processes (Main, Renderer, GPU, Network, Mihomo) | 5-7 processes (Tauri + multi-process WebView2 + Mihomo) | 3-4 processes (`cfw_native` + `cfw-bridge` + `mihomo` + transient `cfw-system`) | **2 processes** (`clashmodern` [UI + in-process Rust FFI] + `mihomo`), or **0 MB UI** (`CFWModernMihomo` service only) in `lightweightMode` |
| **Memory Profile** | ~220-320 MB idle RSS (Chromium + V8 + Node) | ~80-140 MB WebView2 + ~40-70 MB Mihomo | ~105-145 MB total (Go `cfw-bridge` + subprocess spawns + 1s polling + Sentry) | **<= 75 MB Desktop Active Idle**; **<= 52 MB Soft-Trim / <= 37 MB Lightweight**; **<= 45 MB Android Background VPN** |
| **UI Consistency** | HTML/CSS/React | HTML/CSS | Custom Flutter widgets | Single adaptive Flutter codebase (`>=850x603` Desktop, `<640px` Android) with custom `/frontend-design` tokens |

### 3.2 Selected Stack Details

1. **UI Layer (`ClashModern/app`)**:
   - **Flutter 3.50.4 / Dart 3.14.4**, omitting `sentry_flutter` to avoid ~4-6 MB RSS and background telemetry threads.
   - A `PlatformShell` abstraction gates `window_manager`, `tray_manager`, `hotkey_manager`, `desktop_drop`, and the custom 28px window titlebar to `Platform.isWindows || Platform.isLinux`, returning clean no-ops on Android and in headless `flutter test` environments so `MissingPluginException` cannot occur.
2. **Consolidated Core & OS Integration (`ClashModern/core`)**:
   - **Rust `cdylib` (`clashmodern_core.dll` / `libclashmodern_core.so`)** loaded directly via `dart:ffi` and invoked on a dedicated worker isolate for I/O-bound RPCs, so the UI isolate stays responsive.
   - Replaces both `ClashNative/bridge` (Go) and `ClashNative/system` (Rust CLI subprocesses), removing stdio JSON serialization overhead and per-call process spawns.
   - Built with `opt-level = "z"`, `lto = true`, `codegen-units = 1`, `strip = true`, `panic = "abort"`, enforcing a **`<= 12 MiB` stripped shared-library budget**.
   - **Zero-`bindgen` dependency selection** (no `libclang` required on Windows/Android):
     - HTTP/TLS: `ureq` + `rustls` (`ring` backend; no `aws-lc-rs`/NASM/OpenSSL).
     - YAML: `serde_yaml_ng` + `yaml-rust2` for comment-preserving sequence editing (`profile-model`).
     - JS Mixin/Parsers/Actions/Tray scripts: `boa_engine` with `default-features = false` (no ICU/`intl` bloat), instantiated ephemerally per execution (0 KB persistent JS heap) with an 8-second `RuntimeLimits` / instruction-budget interrupt matching Goja parity.
     - Starlark Script Test: Lightweight deterministic pure-Rust `starlark_eval` subset supporting `def main(ctx, metadata)`, `ctx.resolve_ip`, `ctx.geoip`, `ctx.log`, `ctx.in_cidr`, `ctx.match_provider`.
     - 3-way merge: `diffy`; GeoIP MMDB: `maxminddb`; QR PNG: `qrcode` + `png`; OS integration: `windows-sys`/`winreg`/`windows-service` on Windows, `gsettings`/`kwriteconfig5`/`kwriteconfig6`/`systemd-run` + detached PID fallback on Linux.
3. **Windows Service Host (`ClashModern/core-service`)**:
   - Dedicated minimal Rust binary (`clashmodern-service.exe`, ~1.5 MB) serving exclusively as the Windows SCM `CFWModernMihomo` service host, supporting `detach-service` (`lightweightMode`) where the Flutter UI exits completely while `CFWModernMihomo` continues running (**0 MB UI RAM**).
4. **Proxy Engine (`mihomo v1.19.36`, Unmodified)**:
   - **Desktop**: Launches `mihomo[.exe]` with `GOGC=50`, `GOMEMLIMIT=<coreMemLimitMb>MiB` (default `64MiB`, user-tunable with `0` = unlimited), and `GODEBUG=madvdontneed=1`.
   - **Android (`ClashModern/android-core`)**: Go `1.27.5` CGO + JNI library (`libclash.so`) pinning unmodified `github.com/metacubex/mihomo@v1.19.36` into the Go module cache resolved by `resolve-build-tool`, integrating with `ClashVpnService` (`tun.file-descriptor`, `addDisallowedApplication(packageName)`, `runtime/debug.SetMemoryLimit` defaulting to `36MiB`, and `ForceGC` on trim).

---

## 4. Three-Platform Architecture & FFI Contracts

### 4.1 Process Topology

```text
DESKTOP (Windows x64 / Linux amd64)
+-------------------------------------------------------------------------+
| Process 1: clashmodern (Flutter AOT + dart:ffi)                         |
|  |- Adaptive Desktop Views (7 CFW views + Core view)                    |
|  |- PlatformShell (Win/Linux window/tray/hotkey/drop; no-op Android)    |
|  `- In-Process Rust cdylib (clashmodern_core.dll / .so)                 |
|      |- Profile catalog (list.yml), diff3 merge, parser_commands        |
|      |- Ephemeral Boa JS (no-intl, 8s limit) + pure-Rust starlark_eval  |
|      |- Streaming connection snapshot & bounded ring log (<=1500 lines) |
|      |- In-process WinINet/gsettings proxy + proxy-before.json, MMDB,QR |
|      `- Subconverter discovery & on-demand spawn (127.0.0.1:0)          |
+------------------------------------+------------------------------------+
                                     | Local HTTP/WS (127.0.0.1:<port> + Bearer)
                                     v
+-------------------------------------------------------------------------+
| Process 2: mihomo v1.19.36 (child or SCM CFWModernMihomo / systemd)     |
|  `- Tuned with GOGC=50, GOMEMLIMIT=<coreMemLimitMb>MiB (default 64MiB)  |
+-------------------------------------------------------------------------+

ANDROID (arm64-v8a / armeabi-v7a / x86_64)
+-------------------------------------------------------------------------+
| Process: com.clashmodern.app                                            |
|  |- MainActivity (FlutterEngine + dart:ffi -> libclashmodern_core.so)   |
|  |    * Engine destroyed on UI background/close while VPN runs (~0 MB)  |
|  |    * Re-queries MethodChannel on attach to rebind active VPN session |
|  |- MethodChannel ("clashmodern/vpn")                                   |
|  `- ClashVpnService (Foreground Service, survives Activity close)       |
|       |- Owns session state (controllerEndpoint, coreSecret, startedAt, |
|       |    tunFd, systemDnsServers) + handles VpnService.onRevoke()     |
|       |- VpnService.Builder (TUN MTU 9000, addDisallowedApplication)    |
|       |- JNI -> libclash.so (unmodified mihomo v1.19.36 + GOMEMLIMIT)   |
|       `- Passes tunFd -> mihomo tun.file-descriptor; ForceGC on trim    |
+-------------------------------------------------------------------------+
```

### 4.2 Rust FFI C-ABI Surface

```c
typedef struct CmEngine CmEngine;
typedef void (*CmEventCallback)(const char* event_json, void* user_data);

CmEngine* cm_engine_open(const char* home_dir, const char* legacy_dir,
                         const char* core_bin, const char* platform_mode,
                         char** err_out);
void cm_engine_close(CmEngine* engine);
void cm_engine_set_event_callback(CmEngine* engine, CmEventCallback cb, void* user_data);
char* cm_engine_call(CmEngine* engine, const char* method, const char* args_json);
void cm_string_free(char* ptr);
void cm_engine_trim_memory(CmEngine* engine);
```

Full 45+ method surface matching `ClashNative/bridge/main.go` plus live rules and Android VPN coordination:
- **State & Preferences**: `state`, `preferences-schema` (16 Windows / 15 Linux groups + desktop metadata flags for Android hiding), `reset-preferences`, `setting`, `renew-secret`.
- **Proxies & Config**: `proxies`, `group-delay`, `delay`, `choice` (persisting `selected` in `list.yml` and optionally closing active connections via `connProxy`), `configs`, `rules`, `rule-providers`, `providers`, `refresh-rule-provider`, `provider-read`, `provider-write`.
- **Connections & Logs**: `connections`, `connection-list` (Rust-side offset/limit/sort/reverse/frozen/regex filtering + `close-matches`), `close`, `traffic-totals`, `logs` (bounded cursor/batch).
- **Core Lifecycle**: `preview-config`, `validate`, `restart`, `repair-core`, `check-core`, `update-core`, `rollback-core`.
- **Profiles**: `profile-times`, `select`, `import`, `download`, `refresh`, `edit`, `read`, `rename`, `delete`, `reorder`, `profile-info`, `profile-settings`, `profile-copy`, `profile-reveal`, `profile-external`, `profile-home`, `profile-qr`, `profile-parsers`, `profile-diff`, `profile-section`, `profile-add-rule`, `profile-model`, `profile-model-save`.
- **Network, DNS, Scripts & Geo**: `clear-fakeip`, `clear-dns`, `dns-query`, `script-test`, `general-options`, `geo-options`, `update-mmdb`, `update-geo`, `network-interfaces`, `dashboard`, `mixin-docs`, `script-docs`, `open-logs`, `open-folder`, `open-downloads`.
- **System Proxy & Service**: `proxy-on`, `proxy-off`, `proxy-status`, `service-status`, `service-mode`, `detach-service`, `import-folder`, `link-folder`.
- **External Subconverter & Actions**: `subconverter-status`, `subconverter-start`, `subconverter-stop`, `tray-run`, `run-action`, `parser-log`, `actions-log`, `quit`.
- **Android VPN Coordination**: `android-render-runtime` (forces `tun.auto-route: false`, `tun.auto-detect-interface: false`, `tun.auto-redirect: false`, sets `tun.file-descriptor`, populates `default-nameserver`/`proxy-server-nameserver` from `ConnectivityManager.getLinkProperties().dnsServers` with `223.5.5.5`/`119.29.29.29` fallback) and `android-vpn-state` (rebinds newly attached UI engine to active `ClashVpnService`).

### 4.3 CFW `0.20.21` Compatibility Contracts

- **Home & Legacy Import**: Desktop uses `%APPDATA%\ClashModern` (Win) or `$XDG_CONFIG_HOME/ClashModern` (Linux), overridable via `CFW_MODERN_HOME` or `--home`. Reads `%USERPROFILE%\.config\clash\cfw-settings.yaml` (`profilePath`) on first launch only when `ClashModern/profiles/list.yml` does not exist, copying without ever mutating legacy files unless explicitly requested via `link-folder`.
- **Subscription Fetch Hardening**: Default `User-Agent: clash.meta`, `Pragma: no-cache`, case-insensitive header merging, direct/proxy fallback, UTF-8 BOM stripping, non-mapping/empty YAML rejection before overwriting, RFC 5987 `Content-Disposition`, `Subscription-Userinfo` header + first-line YAML comment parsing, `Profile-Update-Interval` clamped to `0..8760`h, `32 MiB` max payload guard, and per-URL `unsafeURLsText` TLS allowlist.
- **3-Way Profile Merge & Revision Guard**: `diffy` merges `.base.yml` -> `.change.yml` cleanly on `refresh` and marks `<<<<<<<` conflicts without corrupting running `runtime.yaml`; `profile-model-save` enforces SHA256 revision checks.
- **External `subconverter` Discovery**: Searches `CFW_SUBCONVERTER_DIR`, `<exe_dir>/subconverter`, `<exe_dir>/../subconverter`, `%LOCALAPPDATA%\CFW-Subconverter`, `%ProgramFiles%\CFW Subconverter` (Win), `/opt/cfw-subconverter`, `~/.local/share/cfw-subconverter` (Linux); copies runtime to `<home>/subconverter-run`, binds `127.0.0.1:<free_port>`, writes `web/config.js`, and cleans up on stop/exit.

---

## 5. Memory Optimization Strategy & Targets

### 5.1 Bloat Root Causes vs Concrete ClashModern Mitigations

| Bloat Source in `ClashElectron/` & `ClashNative/` | Impact | Concrete Mitigation in ClashModern | Expected Savings |
|---|---|---|---|
| Electron Chromium + Node (`ClashElectron/`) | 180-280 MB RSS | Replaced by Flutter AOT + in-process Rust `cdylib` | -150 to -220 MB |
| Separate Go `cfw-bridge` process (`ClashNative/`) | 25-45 MB RSS + stdio allocs | Consolidated into `clashmodern_core` via `dart:ffi` | -22 to -40 MB |
| Repeated `cfw-system` subprocess spawns | Fork/exec overhead | In-process Win32/Linux Rust system calls | -3 to -8 MB |
| `sentry_flutter` + `sentry-go` | 4-6 MB RSS + threads | Completely omitted | -4 to -6 MB |
| Unconditional 1s Dart polling when hidden | GC overhead + 15-30 MB heap | Visibility-gated polling (0 UI polls when hidden); Rust filters and sorts connections and emits <= 100 visible rows; incremental log cursor; `proxies` fetched on demand | -12 to -25 MB |
| Large Dart/Go string ring caches | 5000 log lines cloned | Rust `VecDeque` capped at **1,500 lines OR 384 KiB**; Dart virtualized `ListView.builder` keeps <= 250 active rows | -6 to -12 MB |
| Tray-minimized GPU/Skia/Font working set | 45-70 MB locked in RAM | On minimize-to-tray: evict `PaintingBinding.instance.imageCache`, drop transient page state, call `cm_engine_trim_memory()` (`K32EmptyWorkingSet` / `malloc_trim(0)`). In `lightweightMode`, `detach-service` exits UI completely | -30 to -55 MB (Soft-Trim) / -100% UI (Lightweight) |
| Mihomo default Go GC (`GOGC=100`, unbounded) | 50-90 MB RSS under load | Set `GOGC=50`, `GOMEMLIMIT=64MiB` (Desktop) / `36MiB` (Android) (tunable, `0` = unlimited), `GODEBUG=madvdontneed=1` | -15 to -30 MB |
| Bundled emoji font overhead (`1.4 MB`) | 3-8 MB | Load `TwemojiMozilla.ttf` only where needed (Linux fallback); rely on native `Segoe UI Emoji` / `NotoColorEmoji` on Win/Android | -2 to -5 MB |
| Android background `FlutterEngine` | +45-60 MB background | Destroy `FlutterEngine` on background while `ClashVpnService` + `libclash.so` remain active; invoke `ForceGC` on `onTrimMemory` | -40 to -55 MB |

### 5.2 Measurable Memory Targets (Working Set / RSS / PSS)

Tested against an identical isolated 150-node fixture with Mihomo `v1.19.36` running:

| State | Electron `ClashElectron/` Reference | `ClashNative/` Baseline | **ClashModern Target (Total Process Tree)** |
|---|---|---|---|
| **Desktop Active Idle (Dashboard visible)** | ~220-320 MB | ~105-145 MB | **<= 75 MB** (UI+Core `<= 38 MB`, Mihomo `<= 37 MB`) |
| **Desktop Loaded (150 nodes + 50 conns + 500 logs)** | ~260-380 MB | ~130-180 MB | **<= 95 MB** |
| **Desktop Tray-Minimized (Soft-Trim / Lightweight)** | ~190-260 MB | ~95-135 MB | **<= 52 MB** (Soft-Trim) / **<= 37 MB** (Lightweight, 0 MB UI) |
| **Android Active Foreground (UI + VPN)** | N/A | N/A | **<= 95 MB PSS** |
| **Android Background VPN Active (UI closed)** | N/A | N/A | **<= 45 MB PSS** |

---

## 6. `/frontend-design` UI/UX Design Plan

### 6.1 Pass 1: Design System Tokens, Typography & Layout Wireframes

- **Subject & Audience**: A high-precision daily-driver proxy & traffic engineering workbench for Windows, Linux, and Android power users. Prioritizes instant numeric legibility, 1px-bordered structural hierarchy, and no decorative clutter.
- **Color Palette — two platform skins** (`CmTokens.forSkin`, `app/lib/src/theme/theme.dart`):
  - **Desktop = the original Clash for Windows palette**: light canvas `#FFFFFF`, surface `#FFFFFF` with shadow, rail `#F5F5F5`, border `#DCDCDC`, accent green `#41B883`, error `#D33928`; dark canvas `#2C2A38`, surface `#383645`, rail `#42424E`, border `#554F4F`, accent `#41B883`, error `#F55D5D`.
  - **Android = the Clash Meta for Android palette**: light canvas `#FAFAFA`, surface `#FFFFFF`, accent navy `#1E4376`, stopped card `#808080`, error `#B00020`; dark canvas `#121212`, surface `#202020`, accent `#1976D2`, error `#CF6679`.
  - Shared tokens (`inkPrimary`, `inkMuted`, `accentContainer`, `fieldBg`, `caution`, `divider`) follow the same skins; Material 2 (`useMaterial3: false`), compact density on desktop, standard touch density on Android.

- **Typography**:
  - **Primary UI & CJK**: `MiSans` variable font (`assets/MiSansVF.ttf`) driven through `FontVariation('wght')` at `330` (body), `500` (row title / metadata), `540` (page & section title), `560` (active nav / emphasised label); OS fallback `Segoe UI` (Win) / `Noto Sans CJK SC` (Linux/Android).
  - **Numeric & Code**: `FontFeature.tabularFigures()` on all throughput speeds, session timers, latencies (`ms`), ports, and quota bars; system `monospace` for YAML/JS/Starlark editors, DNS query tables, and log payloads.
  - **Type Scale**: Page Title `20px` (`wght 560`), Section Title `15-16px` (`wght 540-560`), Row Primary `14-15px` (`wght 330`), Metadata `12px` (`wght 330-500`), Badge `11px` (`wght 500`). Strict sentence case everywhere.
- **Layout Concept & Alignment**:
  - Soft-shadow cards without hairline borders (`CmSurface`; radius `10px` desktop / `8px` Android, control radius `6px`), matching both reference designs.
  - **Desktop (`>= 850x603`)**: Persistent `172px` left rail (`bgRail`) anchoring the **Live Telemetry Header** (`↑` / `↓` tabular throughput), 8 navigation items, and bottom **Session Timer + Connection Pulse**; right viewport (`bgCanvas`) pairs a fixed `64px` Page Header (General shows the original logo + name + version header) with a scrollable virtualized workspace. The Proxies page keeps the long vertical group list plus the CFW section navigator on the right edge (20px collapsed rail 18px in from the edge, hover expands, active group auto-scrolls) and the original three-mode switch; the Script test is a quiet icon button.
  - **Android / Narrow (`< 640px`)**: Clash Meta for Android model — one hub screen instead of a tab bar: brand banner, a tappable **status card** (primary when running, flat grey when stopped, tap toggles the Android VPN tunnel), `Proxies` and `Profiles` **cards** whose subtitles carry the current mode and active profile, then `Connections` / `Rules` rows disclosed **only while the core runs**, plus `Logs`, `General`, `Settings`, `Core`. Tapping an entry swaps in the page host: top bar (back / page title / compact `↑`/`↓` / VPN pill) and a scrollable body. The Android Proxies page reproduces CMFA: one scrollable tab per group, a per-group proxy grid, a flash-test FAB, and mode / sort / providers in the overflow menu.

```text
DESKTOP (>= 850 x 603)
+-------------------------------------------------------------------+
| [Pin] [Min] [Max] [Close]  (Custom 28px Titlebar / Linux CSD opt) |
+---------------+---------------------------------------------------+
| ↑  124.5 KB/s |  Page Header (64px): Title / Mode Switch / Search |
| ↓    2.4 MB/s |---------------------------------------------------|
|---------------|                                                   |
| > General     |  Main Content Viewport (bgCanvas #F7F7F7/#000000) |
|   Proxies     |  +---------------------------------------------+  |
|   Profiles    |  | Structured 1px-bordered Surface (#FFF/#2424)|  |
|   Logs        |  | Row / Virtualized Grid / List               |  |
|   Connections |  +---------------------------------------------+  |
|   Rules       |                                                   |
|   Settings    |                                                   |
|   Core        |                                                   |
|---------------|                                                   |
|   01 : 24 : 09|                                                   |
| ● Connected   |  [Actionable Error Banner only when disconnected] |
+---------------+---------------------------------------------------+

ANDROID MOBILE (e.g. 390 x 844) — hub screen
+---------------------------------------+
| (logo)  ClashModern                   |
+---------------------------------------+
| [✓ Running                            |
|  ↑ 42KB/s   ↓ 1.2MB/s       [VPN ON] ]|  tap = start/stop tunnel
+---------------------------------------+
| [⌘ Proxies          Rule           > ]|  only while running
| [▤ Profiles         HK-Premium     > ]|
+---------------------------------------+
|  Connections                        > |  only while running
|  Rules                              > |  only while running
|  Logs                               > |
|  General                            > |
|  Settings                           > |
|  Core                               > |
+---------------------------------------+

ANDROID MOBILE — page host (after tapping an entry)
+---------------------------------------+
| [<] Proxies   ↑ 42KB/s ↓ 1.2MB/s [VPN]|
+---------------------------------------+
|                                       |
|  Full-width Single-Column Viewport    |
|  - Touch targets >= 48dp              |
|  - Responsive 1-col / 2-col Proxies   |
|  - BottomSheet for Profile Actions    |
|  - Segmented strip inside Live / More |
|                                       |
+---------------------------------------+
```

### 6.2 Pass 2: Anti-Cliché Review & Complete 7+1 Views

- **Anti-Cliché Refinement**: Replaced generic warm-cream/near-black clichés, drop-shadow SaaS cards (`rgba(0,0,0,.1)`), ALL-CAPS eyebrow labels, and middle-dot (`A · B · C`) meta strings with flat hairline-separated slate surfaces, sentence-case headers, tabular telemetry, and two-part status pills (`Mihomo v1.19.36` + `Running`).
- **Complete 7+1 View Coverage & Actionable Empty/Error States**:
  1. **General**: Mihomo version pill, Ports (Mixed/Socks/HTTP + Terminal/Random/Edit), Allow LAN (+ Interfaces modal), Log Level, IPv6, Clash Core (Dashboard, Firewall [Win], Preview Config with section jump, DNS Query, Script Test), Home Directory, GeoIP DB, UWP Loopback & TAP [Win], Service Mode [Win/Linux] or **VPN Tunnel Toggle [Android]**, TUN Mode (+ Settings modal), Mixin (+ YAML/JS editor), System Proxy [Win/Linux], Start with OS [Win/Linux].
  2. **Proxies**: Mode Switcher (`Global`, `Rule`, `Direct` + local `Script` evaluator launcher), Search Filter, collapsible group sections with active node, Locate Selected, Hide Timed-Out, Concurrent Group Delay test, context menu (`Go to group`, `Show connections`, `Run script`), virtualized `SliverGrid` node tiles with tabular latency badge. *Empty state*: `"No proxy groups in active profile"` + `"Go to Profiles"` CTA.
  3. **Profiles**: URL bar (Paste/Clear) + `Download` / `Update All` / `Import` + Drag-drop (Desktop) / Document picker (Android). Responsive 1-4 column grid with `4px` `accentSignal` active strip, host + age, tabular quota bar, and full 14/13/9-item Context Menu (Desktop right-click / Android BottomSheet). *Empty state*: `"No profiles yet"` + `"Paste subscription URL or import local YAML"`.
  4. **Logs**: Mode badge, Regex Search, Level filter (`info`/`debug`), `Clear`, `Start`/`Stop`, virtualized list with tap-to-copy and context quick-add rule (`DOMAIN`, `DOMAIN-SUFFIX`). *Empty state*: `"No logs recorded"` + `"Generate network traffic or switch log level to debug"`.
  5. **Connections**: Active count, debounced Regex Search, `Pause`/`Resume`, Total `↑`/`↓`, 6 sort controls with reverse toggle, `Close All` (filter-aware), virtualized 54px rows, Detail dialog with `Add Rule` & copy. *Empty state*: `"No active connections"` / `"No matching connections"` + `"Clear filter"`.
  6. **Rules**: Live Mihomo `/rules` viewer, Search filter, Rule Providers list with manual refresh, `"Edit Profile Rules"` shortcut. *Empty state*: `"No active rules loaded"` + `"Check profile or switch from Direct mode"`.
  7. **Settings**: All 16 Windows / 15 Linux / Android-adapted preference groups with right-edge section quick-jump rail (Desktop) / filter chips (Mobile), inline Reset All / Force Quit / Quit, right-aligned switches, inline validation.
  8. **Core (Maintenance & Subconverter)**: Core version + update check/install/rollback, Validate Config (`mihomo -t`), Restart Core, Open Logs/Config Folder, Link/Import Profiles Folder, Flush FakeIP, Flush DNS, External `subconverter` status + Start/Open/Stop, Language (`English` / `简体中文`), MiSans attribution.

---

## 7. Three-Platform Build & Verification Plan

### 7.1 Build & Packaging Pipelines
- **Windows (`x64`)**: `ClashModern/tools/build-windows.ps1` + `package-windows.ps1` enters MSVC (`ClashNative/.build/msvc/VC/Auxiliary/Build/vcvars64.bat` while deferred), runs `cargo test --locked` and `cargo build --locked --release -p clashmodern_core -p clashmodern-service` (asserting `<= 12 MiB` stripped), runs `flutter build windows --release`, stages runtime assets into `ClashModern/.build/components/windows`, signs via the shared policy + catalog signing, and outputs `dist/ClashModern/ModernSparkle-<version>-windows-x64-setup.exe` via Inno Setup `7.1.1`.
- **Linux (`amd64` via WSL Debian)**: `ClashModern/tools/build-linux.sh` + `package-linux.sh` compiles Rust & Flutter via the ext4 Linux SDK/cache layout and packages `dist/ClashModern/ModernSparkle-<version>-linux-<arch>.deb` + `.sha256` under `fakeroot`.
- **Android (`arm64-v8a`, `armeabi-v7a`, `x86_64`)**: `ClashModern/tools/build-android.ps1` compiles `libclash.so` (`ClashModern/android-core`, `go1.27.5` + NDK 30.0.16248370 `clang`) and `libclashmodern_core.so` (`ClashModern/core`, `cargo build --locked --release --target ...` with explicit NDK `CC_<triple>`/`AR_<triple>` for `ring`), copies both into `jniLibs/<abi>/`, and runs `flutter build apk --release --split-per-abi` + universal APK into `dist/ClashModern/`.

### 7.2 Verification Matrix

| Check ID | Scope | Verification Command / Method | Pass Criteria |
|---|---|---|---|
| `V-SAFETY` | Workspace & Live CFW | Process & SHA256 check on `1796993576388.yml`, `git status` on `ClashElectron/` & `ClashNative/` | reference trees clean; live CFW PIDs & SHA256 unchanged |
| `V-RUST` | Core Unit Tests | `cargo test --locked` (Win MSVC + WSL Linux) | 100% pass (catalog, diff3, BOM/empty guard, Boa JS 8s limit, `starlark_eval`, connections, 16/15 prefs) |
| `V-FLUTTER` | UI & Layout Tests | `flutter analyze` + `flutter test` | 0 analyzer errors; Desktop `850x603` & Mobile `390x844` zero overflow; all 7+1 views + Light/Dark + empty/error states |
| `V-E2E-CORE` | Real Mihomo E2E | `PYTHONUTF8=1 python ClashModern/tests/e2e/core_flow.py` & `general_flow.py` | Isolated dynamic-port Mihomo `v1.19.36` + `subconverter` + `/rules` + `/providers/rules` + `/connections` + `dns-query` + `script-test` all green |
| `V-BUILD-3P` | 3-Platform Artifacts | `build-windows.ps1`, WSL `build-linux.sh`, `build-android.ps1` | Signed Win installer, Linux `.deb`, and Android `.apk` (verified `libclash.so` + `libclashmodern_core.so` + `libflutter.so`) |
| `V-MEM` | Memory Benchmark | `PYTHONUTF8=1 python ClashModern/tests/e2e/mem_bench.py` | Meets §5.2 RSS/Working Set targets vs Electron (portable `innounp.exe` via `--innounp`) and `ClashNative/` |
| `V-UI-AUDIT` | Visual Screenshot Audit | Desktop `850x603`/`1280x800` Light/Dark + Mobile `390x844` renders + optional `adb` run | Independent reviewer confirms all 7+1 views complete, zero clipping/truncation, actionable empty/error states |

---

## 8. `/learn` Candidate Reusable Rules & Skill Proposals

After implementation and verification, distill the following verified patterns into reusable project rules or skills:

1. **No-`bindgen` Cross-Platform Rust FFI Rule**: On Windows/Android cross-build environments lacking `libclang`, avoid Rust crates requiring `bindgen` (`rquickjs-sys`, `aws-lc-rs`). Prefer pure-Rust `boa_engine` (`default-features = false` + explicit 8s instruction/deadline limit), lightweight pure-Rust DSL evaluators, and `ureq`/`rustls` (`ring` with explicit NDK `CC_<triple>`/`AR_<triple>`) with `.build-tool/toolchains/rust/{rustup,cargo}`.
2. **Android Single-Process Detachable-UI + `VpnService` Pattern**: Keep `VpnService` + Go `libclash.so` (`GOMEMLIMIT` + `addDisallowedApplication`) in the main app process while destroying `FlutterEngine` on UI backgrounding, avoiding Android 10+ `noexec` violations and multi-process AIDL complexity while keeping background VPN memory <= 45 MB PSS.
3. **Visibility-Gated Polling & Working-Set Trim for Tray Apps**: Disable 1s UI state polling whenever a desktop tray app is hidden; keep background tray updates in native Rust code, flush Flutter `imageCache` and transient view models on minimize-to-tray, and call OS working-set trim (`EmptyWorkingSet` / `malloc_trim(0)`).
