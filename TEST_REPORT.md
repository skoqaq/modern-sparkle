# Component build and test report

This report tracks the build, automated test, real-core end-to-end (E2E), and live runtime verification results across all products in this repository.

Last updated: `2026-12-20` (all builds and tests completed).

## Test signing and isolation principles

All builds and tests in this run follow these constraints:

- **No production Authenticode signing:** Tests skip `src/sign.ps1`, `src/sign-runtime.ps1`, and `Native/tools/sign-bundle.ps1`.
- **Android debug signing:** The Android build uses the debug signing configuration in `ClashModern/app/android/app/build.gradle.kts`.
- **Isolated data directories:** Runtime tests write exclusively under `.build/test-run/` and never touch `%APPDATA%\CFW Mihomo *`, `%APPDATA%\ClashModern`, or `%APPDATA%\CFW Native`.
- **No service mutations:** E2E runs omit `--service` so existing Windows Service Control Manager (SCM) services remain unchanged.

## Component status summary

| Component | Build | Unit and lint | Real-core E2E | Live runtime test | Status |
| --- | --- | --- | --- | --- | --- |
| Electron MIUIX (`src/`) | Passed (unsigned test stage) | Passed | N/A | Passed (CDP) | Passed |
| Electron Classic (`src/`) | Passed (patch + minify + check) | Passed | N/A | Covered by MIUIX stage | Passed |
| ClashModern Windows (`ClashModern/`) | Passed (`6.27 MiB` DLL) | Passed (`137` Rust, `64` Flutter) | Passed | Passed (launch smoke) | Passed |
| ClashModern Android (`ClashModern/`) | Passed (`245.0 MB` debug APK) | Go tests passed | N/A (Android core) | Passed on `emulator-5554` (1 minor banner issue) | Passed with note |
| Native Windows (`Native/`) | Passed (`cfw_native.exe`) | Passed (`3` Rust, Go, `9` Flutter) | Passed | Passed (launch smoke) | Passed |
| Shared PowerShell (`general-windows.ps1`) | N/A | Pure ASCII, `0` parse errors | N/A | Passed | Passed |
| Local Subconverter (`src/subconverter.cjs`) | Local binary tested | N/A | Passed in ClashModern E2E | Passed (absolute path) | Passed |

## Electron (Classic and MIUIX)

### Build and patch verification

Both editions patch cleanly from `.build/work/cfw-render.js` and `.build/work/cfw-main.js` with `src/patch.py`, minify via `rolldown`, and pass `node --check`:

- **MIUIX:** `renderer.js` `6047735 -> 3273136` bytes; `main.js` `69110 -> 31946` bytes; packed to `.build/test-run/electron-miuix/resources/app.asar`.
- **Classic:** `renderer.js` `6047735 -> 3273136` bytes; `main.js` `69114 -> 31950` bytes.
- **Lint checks:** `ruff check src/patch.py` and `ruff format --check src/patch.py` pass; `node --check` passes on `src/clipboard.cjs`, `src/runtime.cjs`, and `src/subconverter.cjs`.

### Live CDP functional test (MIUIX)

Launched `.build/test-run/electron-miuix/Clash for Windows.exe --user-data-dir=.build/test-run/electron-data --remote-debugging-port=9229` and drove the UI through Chrome DevTools Protocol (CDP):

| Check | Result | Evidence |
| --- | --- | --- |
| App mount and MIUIX locale | Passed | `{"found":true,"port":0,"coreVersion":"Meta.Core","htmlLang":"zh-CN","isMiuix":true}` |
| **选择终端** dialog layout | Passed | `cardWidth: 440`; **CMD**, **PowerShell**, **Windows Terminal**, and **仅复制命令** all report `clipped: false` |
| **仅复制命令** -> **CMD** | Passed | Clipboard received `set "http_proxy=http://127.0.0.1:0" & set "https_proxy=http://127.0.0.1:0"` |
| `handlePortClick()` -> **PowerShell** | Passed | Clipboard received `$Env:http_proxy="http://127.0.0.1:0";$Env:https_proxy="http://127.0.0.1:0"` |
| Sidebar navigation | Passed | Clicked all 7 views (**常规**, **代理**, **配置**, **日志**, **连接**, **设置**, **内核**) |

Note: Because the test used an empty `--user-data-dir` with no pre-existing `config.yaml`, `port` stayed `0` and the renderer logged `ECONNREFUSED 127.0.0.1:62910` before a profile started.

## ClashModern (Windows)

### Build and unit tests

Ran `ClashModern/tools/build-windows.ps1` (no `-Package`, no production signing):

- **Artifact:** `ClashModern/app/build/windows/x64/runner/Release/clashmodern.exe`
- **Core DLL size:** `clashmodern_core.dll` is `6.27 MiB` (`6579200` bytes), below the `12 MiB` limit.
- **Rust tests (`cargo test --workspace --locked --offline`):** `clashmodern-service` `1` passed, `clashmodern_core` `133` passed, `profile_transactions` `3` passed (`0` failed).
- **Rust lint (`cargo clippy` and `cargo fmt --all -- --check`):** Passed with no warnings.
- **Flutter checks (`ClashModern/app`):** `flutter analyze --no-fatal-infos` reported `No issues found!`; `flutter test` passed `64/64` tests (including updated `profile_edit_effect_test.dart` asserting `select` instead of `refresh`).

### Real-core E2E tests

Ran against `ClashModern/.build/components/windows/clashmodern_core.dll` and `mihomo.exe` (`PYTHONUTF8=1`):

- **`ClashModern/tests/e2e/core_flow.py --windows`:**
  `{"passed": true, "version": {"meta": true, "version": "v1.19.34"}, "preferencesGroups": 16, "mixedPort": 61180, "subconverter": "http://127.0.0.1:57448/"}`
- **`ClashModern/tests/e2e/general_flow.py`:**
  `{"passed": true, "version": "v1.19.34", "systemProxyTested": false}`

### Live launch smoke test

Launched `clashmodern.exe --home .build/test-run/cm-home` for 6 seconds:

- Process stayed alive (`CLASHMODERN_ALIVE=True`).
- Created `<home>\instance.lock` and `<home>\settings.yaml`.

## ClashModern (Android)

Built the universal APK using the local SDK in `ClashModern/.build/android-sdk` and verified it on `emulator-5554`:

- **Build command:** `ClashModern/tools/build-android.ps1 -UniversalOnly` (`assembleRelease` completed in `754.0s`).
- **Artifact:** `ClashModern/dist/ClashModern.2026.12.android.apk` (`256855728` bytes, `245.0 MB`).
- **Go unit tests (`android_core`):** `TestComputeMemoryLimitBytes`, `TestApplyMemoryLimitAndForceGC`, `TestVersionString`, `TestAndroidTunAndControllerOverride`, and `TestValidateAndStartStopCore` passed.
- **Native library check:** Verified `libclash.so`, `libclashmodern_core.so`, and `libflutter.so` exist for all three ABIs:
  - `arm64-v8a`: `libclash.so` (`58744776` B), `libclashmodern_core.so` (`7315512` B), `libflutter.so` (`11346352` B)
  - `armeabi-v7a`: `libclash.so` (`55181200` B), `libclashmodern_core.so` (`4690492` B), `libflutter.so` (`8458404` B)
  - `x86_64`: `libclash.so` (`63320968` B), `libclashmodern_core.so` (`8656304` B), `libflutter.so` (`12467088` B)
- **Debug signature verification (`apksigner verify --print-certs`):**
  - Signer DN: `C=US, O=Android, CN=Android Debug`
  - SHA-256: `c5bc33e3472df0003ddf4e613cb595136973cf2f1b84a4389bd479736ba69e5a`

### Live emulator verification (`emulator-5554`)

Two wireless physical devices were also attached, so all `adb` commands pinned `-s emulator-5554`:

| Check | Result | Evidence |
| --- | --- | --- |
| Streamed install | Passed | `adb -s emulator-5554 install -r` returned `Success` |
| Cold launch | Passed | Package `com.clashmodern.clashmodern` running (`PID=9780`); Impeller OpenGLES initialized |
| Crash and native load logcat | Passed | No `AndroidRuntime` crashes or `libclash.so` / `libclashmodern_core.so` load errors |
| Mobile layout screenshot | Passed with note | Clean MIUIX hub layout (**Stopped / VPN OFF**, **Profiles**, **Logs**, **General**, **Settings**, **Core**) with no overflow; red bottom banner shows `traffic-totals: Bad state: http://127.0.0.1:35987/connections: ...` while VPN/core is stopped |

Screenshot artifact (local ignored path): `.build/test-run/android-emulator.png` (`93114` bytes).

Note: Gradle reported two non-blocking warnings: `desktop_drop` still applies the legacy Kotlin Gradle Plugin, and `desktop_drop`/`file_selector_android` request NDK `28.2.13676358` while the project pins `27.2.12479018`.

## Native (Windows)

### Build and unit tests

Ran `Native/tools/build.ps1` with vendored Go, Rust, and Flutter toolchains (no signing):

- **Artifact:** `Native/desktop/build/windows/x64/runner/Release/cfw_native.exe`
- **Go (`Native/bridge`):** `gofmt -l .` clean; `go vet ./...` passed; `go test ./...` passed (`cfw-native/bridge` and `cfw-native/bridge/scripttest`).
- **Rust (`Native/system`):** `cargo fmt --all -- --check` clean; `cargo clippy --workspace --all-targets --locked --offline` passed; `cargo test` passed `3/3` tests (including legacy 3-element backup upgrade fix in `src/main.rs`).
- **Flutter (`Native/desktop`):** `flutter analyze --no-fatal-infos` reported `No issues found!`; `flutter test` passed `9/9` tests.

### Real-core E2E tests

Ran against `.build/test-run/native-components` (fresh `cfw-bridge.exe`, `cfw-system.exe`, `mihomo.exe v1.19.34`, `src/general-windows.ps1`):

- **`Native/tests/core_flow.py --windows`:** Passed (`migration, selection, restored group, refresh, reorder, rollback, rename, delete, shutdown`).
- **`Native/tests/general_flow.py`:** Passed (`Official core DNS A/AAAA, local Script Test and unchanged live rule mode`, `live and offline version, port 0/edit/random, LAN, IPv6, logging, TUN preferences, Mixin preview and GeoIP`).

### Live launch smoke test

Launched `Native/desktop/build/windows/x64/runner/Release/cfw_native.exe --home .build/test-run/native-home` for 6 seconds:

- Process stayed alive (`NATIVE_ALIVE=True`).

## Shared PowerShell and Subconverter

### `general-windows.ps1` checks

Both `src/general-windows.ps1` and `ClashModern/tools/general-windows.ps1` pass:

- Pure ASCII (`nonAscii=0`) and Windows PowerShell 5.1 syntax parse (`parseErrors=0`).
- `-Action FirewallStatus -Request e30=` returns `false` with exit code `0` for both `Classic` and `Modern`.
- `-Action Terminal` with `port: 0` exits with code `1` and throws `Set a mixed port before opening a terminal.`.

### `src/subconverter.cjs` smoke test

Using `.build/subconverter/extract-win/subconverter/subconverter.exe` and `subconverter/` assets with `CFW_SUBCONVERTER_DIR`:

- **Absolute `userDataDir`:** Passed (`available: true`, `GET /version` returned `200 subconverter v0.9.1-mihomo backend`, clean `stop()`).
- **Relative `userDataDir`:** Failed with `spawn ... ENOENT` because `spawn(path.join(work, 'subconverter.exe'), [], { cwd: work })` resolves a relative executable path relative to `cwd`. Electron always supplies an absolute `userData` path at runtime, so this only affects direct Node scripts passing a relative path.

## Known follow-up items

The following pre-existing items were identified during audit and testing and are not modified in this pass:

1. **ClashModern Android cold-start `traffic-totals` banner:** Suppress or pause `traffic-totals` polling while the Android VPN/core is stopped so a fresh launch does not show a red error banner (`http://127.0.0.1:<port>/connections`).
2. **`src/subconverter.cjs`:** Resolve `work` with `path.resolve(...)` before calling `spawn` so relative `userDataDir` callers also succeed.
3. **`Native/` custom install firewall check:** On non-default install paths with Service Mode inactive, `src/general-windows.ps1` elevates the copy in `CFW Native Service\`, which rejects `<installDir>\native\mihomo.exe`.
4. **`Native/` Service Mode update:** `service-mode` (`key: "update"`) re-registers without copying newer `mihomo.exe` or `cfw-system.exe` to `CFW Native Service\`.
5. **`Native/desktop/lib/activity_pages.dart`:** Log host extraction and quick-add rule generation truncate bracketed IPv6 addresses and emit `IP-CIDR .../32` instead of `IP-CIDR6 .../128`.
6. **`Native/desktop/lib/preferences.dart`:** The confirmation dialog for **DNS Cache** (`clear-dns`) displays the Fake IP cache message instead of a DNS cache message.

## ClashModern desktop UX round (2026-12-20, second pass after Android)

Scope: verify the ClashModern Flutter desktop UI against the current MIUIX tokens (`src/miuix.css`), then re-run the full real-machine functional suite on Windows and Linux (WSL). Android was already verified earlier the same day.

### MIUIX compliance fixes applied (`ClashModern/app/lib`)

The `CmTokens` palette already matched `src/miuix.css` field-for-field in both modes. Drift was at the widget layer, left over from the earlier slate/green accent design:

| # | Location | Was | MIUIX spec | Fix |
| --- | --- | --- | --- | --- |
| 1 | `cm_widgets.dart` primary button / `CmSegmentedSelect` selected text / `settings_view.dart` filter chips (dark mode) | `0xFF0B1F17` (green-black) | `--mi-on-primary: #ffffff` | `tokens.inkOnAccent` |
| 2 | `CmToggle` off-track | `0xFF2D3442` / `0xFFD0D6E0` (slate) | `--switch-bgc` (`--mi-secondary`) | new `secondary` token `#E6E6E6` / `#505050` |
| 3 | `CmSegmentedSelect` container | `bgRail` r12 p2 (dark `#141414`) | `.btns` = `--mi-secondary-variant`, r14, p3 | new `secondaryVariant` token `#F0F0F0` / `#434343` |
| 4 | `profiles_view.dart` subscription meter track | `bgRail` (invisible on dark cards) | `.profile-meter` = `--mi-secondary` | `tokens.secondary` |
| 5 | `_RailItem` selected state | white card + outline + 3px indicator bar | `.menu .item.selected` = `--mi-active` pill, accent text, w600 | `accentContainer` pill, no border, geometry unchanged |
| 6 | proxy node card | r12, selected border 1.5px | `.proxy-item .info` r16, color-only selection | `panelRadius`, uniform 1px |

Goldens refreshed (`golden_mobile_test.dart` 21 + `golden_android_test.dart` 4); `flutter test` 76/76, `flutter analyze` clean, `dart format` clean.

### UX observations (recorded, not changed)

- `CmSectionNavigator` collapsed state renders bare group initials down the right edge (17 letters on Settings) with no container or tooltip; reads as stray glyphs until hovered. Deliberate feature (`proxyMiniListWidth`, 0 hides it); suggest a subtle pill background or default-off.
- Core spawn failure (e.g. `CFW_CORE` pointing at a missing binary) surfaces the raw OS text (`系统找不到指定的路径。 (os error 3)`) in the banner. This is outside the M5 `CoreRpcException` mapping; consider a "core failed to start" prefix.
- Probe-only: mihomo logs a `cache.db` open error when `--home` is a `\\?\`-prefixed temp path with mixed separators; real installs use `%APPDATA%`/`$XDG_CONFIG_HOME` and are unaffected.

### Windows real-machine results

- Build: `tools/build-windows.ps1` clean; DLL 6.28 MiB (< 12 MiB limit); Rust tests 137 passed; `flutter test` 76/76.
- E2E (`PYTHONUTF8=1`, isolated temp homes, `CFW_SUBCONVERTER_DIR` staging exe+`pref.toml`+assets): `core_flow.py --windows` passed (16 preference groups, real subconverter convert, mihomo v1.19.34); `general_flow.py` passed (DNS A/AAAA, Script Test, version, ports, LAN, IPv6, logging, TUN prefs, Mixin, GeoIP).
- UI probe: `tests/ui/capture_desktop_screenshots.ps1` drove the real rebuilt exe through all 8 views at 850x603 + 1280x800, light + dark, populated/error/empty scenarios: 64 screenshots under `ClashModern/dist/screenshots/desktop/`, window clamp and layouts verified visually; error banner shows Retry/Restart-core actions.
- Memory: `mem_bench.py --quick-idle --skip-electron --skip-native` desktop active idle 235.6 MiB (2p) vs. recorded 230.2–231.9 MiB: Flutter-embedder architectural footprint, no regression.

### Linux (WSL) real-machine results

- Build: `tools/build-linux.sh` clean; `libclashmodern_core.so` 8.68 MiB; Flutter bundle built from the fixed sources (tray_manager `app_indicator_new` deprecation warning is upstream).
- E2E: `core_flow.py` passed with **15 preference groups** (System Proxy correctly absent on Linux, per spec) and real subconverter; `general_flow.py` passed.
- Launch smoke: bundle binary ran under WSLg (`DISPLAY=:0`), window created, isolated home initialized (`settings.yaml`, `profiles/`, `logs/`, `tray-status.png`); process alive past 6 s. Screenshots skipped (no grim/ImageMagick in WSLg; Windows captures cover the identical widget tree).

### Not run this round

- `general_flow.py --system-proxy` (Windows): mutates the global proxy registry key while the live CFW instance is routing this machine's traffic; deferred.
- Loaded/tray/lightweight memory states: covered by the recorded baselines; only the quick idle check was re-run.
