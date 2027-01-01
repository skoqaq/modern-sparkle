# Component build and test report

> **Historical snapshot (2026-12-20):** Archived report from before the `2027.01.002` release line, Vue 3 TS rewrite of `ClashElectron`, Rust SCM service host, and directory rename. See [docs/test-report.md](../test-report.md) for current status.

This report tracks the build, automated test, real-core end-to-end (E2E), and live runtime verification results across all products in this repository.

Last updated: `2026-12-20` (all builds and tests completed).

## Test signing and isolation principles

All builds and tests in this run follow these constraints:

- **No production Authenticode signing:** Tests skip `electron/sign.ps1`, `electron/sign-runtime.ps1`, and `Native/tools/sign-bundle.ps1`.
- **Android debug signing:** The Android build uses the debug signing configuration in `modern/app/android/app/build.gradle.kts`.
- **Isolated data directories:** Runtime tests write exclusively under `.build/test-run/` and never touch `%APPDATA%\CFW Mihomo *`, `%APPDATA%\ClashModern`, or `%APPDATA%\CFW Native`.
- **No service mutations:** E2E runs omit `--service` so existing Windows Service Control Manager (SCM) services remain unchanged.

## Component status summary

| Component | Build | Unit and lint | Real-core E2E | Live runtime test | Status |
| --- | --- | --- | --- | --- | --- |
| Electron MIUIX (`src/`) | Passed (unsigned test stage) | Passed | N/A | Passed (CDP) | Passed |
| Electron Classic (`src/`) | Passed (patch + minify + check) | Passed | N/A | Covered by MIUIX stage | Passed |
| ClashModern Windows (`modern/`) | Passed (`6.27 MiB` DLL) | Passed (`137` Rust, `64` Flutter) | Passed | Passed (launch smoke) | Passed |
| ClashModern Android (`modern/`) | Passed (`245.0 MB` debug APK) | Go tests passed | N/A (Android core) | Passed on `emulator-5554` (1 minor banner issue) | Passed with note |
| Native Windows (`Native/`) | Passed (`cfw_native.exe`) | Passed (`3` Rust, Go, `9` Flutter) | Passed | Passed (launch smoke) | Passed |
| Shared PowerShell (`general-windows.ps1`) | N/A | Pure ASCII, `0` parse errors | N/A | Passed | Passed |
| Local Subconverter (`electron/subconverter.cjs`) | Local binary tested | N/A | Passed in ClashModern E2E | Passed (absolute path) | Passed |

## Electron (Classic and MIUIX)

### Build and patch verification

Both editions patch cleanly from `.build/work/cfw-render.js` and `.build/work/cfw-main.js` with `electron/patch.py`, minify via `rolldown`, and pass `node --check`:

- **MIUIX:** `renderer.js` `6047735 -> 3273136` bytes; `main.js` `69110 -> 31946` bytes; packed to `.build/test-run/electron-miuix/resources/app.asar`.
- **Classic:** `renderer.js` `6047735 -> 3273136` bytes; `main.js` `69114 -> 31950` bytes.
- **Lint checks:** `ruff check electron/patch.py` and `ruff format --check electron/patch.py` pass; `node --check` passes on `electron/clipboard.cjs`, `electron/runtime.cjs`, and `electron/subconverter.cjs`.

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

Ran `modern/tools/build-windows.ps1` (no `-Package`, no production signing):

- **Artifact:** `modern/app/build/windows/x64/runner/Release/clashmodern.exe`
- **Core DLL size:** `clashmodern_core.dll` is `6.27 MiB` (`6579200` bytes), below the `12 MiB` limit.
- **Rust tests (`cargo test --workspace --locked --offline`):** `clashmodern-service` `1` passed, `clashmodern_core` `133` passed, `profile_transactions` `3` passed (`0` failed).
- **Rust lint (`cargo clippy` and `cargo fmt --all -- --check`):** Passed with no warnings.
- **Flutter checks (`modern/app`):** `flutter analyze --no-fatal-infos` reported `No issues found!`; `flutter test` passed `64/64` tests (including updated `profile_edit_effect_test.dart` asserting `select` instead of `refresh`).

### Real-core E2E tests

Ran against `modern/.build/components/windows/clashmodern_core.dll` and `mihomo.exe` (`PYTHONUTF8=1`):

- **`modern/tests/e2e/core_flow.py --windows`:**
  `{"passed": true, "version": {"meta": true, "version": "v1.19.34"}, "preferencesGroups": 16, "mixedPort": 61180, "subconverter": "http://127.0.0.1:57448/"}`
- **`modern/tests/e2e/general_flow.py`:**
  `{"passed": true, "version": "v1.19.34", "systemProxyTested": false}`

### Live launch smoke test

Launched `clashmodern.exe --home .build/test-run/cm-home` for 6 seconds:

- Process stayed alive (`CLASHMODERN_ALIVE=True`).
- Created `<home>\instance.lock` and `<home>\settings.yaml`.

## ClashModern (Android)

Built the universal APK using the local SDK in `modern/.build/android-sdk` and verified it on `emulator-5554`:

- **Build command:** `modern/tools/build-android.ps1 -UniversalOnly` (`assembleRelease` completed in `754.0s`).
- **Artifact:** `modern/dist/ClashModern.2026.12.android.apk` (`256855728` bytes, `245.0 MB`).
- **Go unit tests (`android-core`):** `TestComputeMemoryLimitBytes`, `TestApplyMemoryLimitAndForceGC`, `TestVersionString`, `TestAndroidTunAndControllerOverride`, and `TestValidateAndStartStopCore` passed.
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

Ran against `.build/test-run/native-components` (fresh `cfw-bridge.exe`, `cfw-system.exe`, `mihomo.exe v1.19.34`, `electron/general-windows.ps1`):

- **`Native/tests/core_flow.py --windows`:** Passed (`migration, selection, restored group, refresh, reorder, rollback, rename, delete, shutdown`).
- **`Native/tests/general_flow.py`:** Passed (`Official core DNS A/AAAA, local Script Test and unchanged live rule mode`, `live and offline version, port 0/edit/random, LAN, IPv6, logging, TUN preferences, Mixin preview and GeoIP`).

### Live launch smoke test

Launched `Native/desktop/build/windows/x64/runner/Release/cfw_native.exe --home .build/test-run/native-home` for 6 seconds:

- Process stayed alive (`NATIVE_ALIVE=True`).

## Shared PowerShell and Subconverter

### `general-windows.ps1` checks

Both `electron/general-windows.ps1` and `modern/tools/general-windows.ps1` pass:

- Pure ASCII (`nonAscii=0`) and Windows PowerShell 5.1 syntax parse (`parseErrors=0`).
- `-Action FirewallStatus -Request e30=` returns `false` with exit code `0` for both `Classic` and `Modern`.
- `-Action Terminal` with `port: 0` exits with code `1` and throws `Set a mixed port before opening a terminal.`.

### `electron/subconverter.cjs` smoke test

Using `.build/subconverter/extract-win/subconverter/subconverter.exe` and `subconverter/` assets with `CFW_SUBCONVERTER_DIR`:

- **Absolute `userDataDir`:** Passed (`available: true`, `GET /version` returned `200 subconverter v0.9.1-mihomo backend`, clean `stop()`).
- **Relative `userDataDir`:** Failed with `spawn ... ENOENT` because `spawn(path.join(work, 'subconverter.exe'), [], { cwd: work })` resolves a relative executable path relative to `cwd`. Electron always supplies an absolute `userData` path at runtime, so this only affects direct Node scripts passing a relative path.

## Known follow-up items

The following pre-existing items were identified during audit and testing and are not modified in this pass:

1. **ClashModern Android cold-start `traffic-totals` banner:** Suppress or pause `traffic-totals` polling while the Android VPN/core is stopped so a fresh launch does not show a red error banner (`http://127.0.0.1:<port>/connections`).
2. **`electron/subconverter.cjs`:** Resolve `work` with `path.resolve(...)` before calling `spawn` so relative `userDataDir` callers also succeed.
3. **`Native/` custom install firewall check:** On non-default install paths with Service Mode inactive, `electron/general-windows.ps1` elevates the copy in `CFW Native Service\`, which rejects `<installDir>\native\mihomo.exe`.
4. **`Native/` Service Mode update:** `service-mode` (`key: "update"`) re-registers without copying newer `mihomo.exe` or `cfw-system.exe` to `CFW Native Service\`.
5. **`Native/desktop/lib/activity_pages.dart`:** Log host extraction and quick-add rule generation truncate bracketed IPv6 addresses and emit `IP-CIDR .../32` instead of `IP-CIDR6 .../128`.
6. **`Native/desktop/lib/preferences.dart`:** The confirmation dialog for **DNS Cache** (`clear-dns`) displays the Fake IP cache message instead of a DNS cache message.

## ClashModern desktop UX round (2026-12-20, second pass after Android)

Scope: verify the ClashModern Flutter desktop UI against the current MIUIX tokens (`electron/miuix.css`), then re-run the full real-machine functional suite on Windows and Linux (WSL). Android was already verified earlier the same day.

### MIUIX compliance fixes applied (`modern/app/lib`)

The `CmTokens` palette already matched `electron/miuix.css` field-for-field in both modes. Drift was at the widget layer, left over from the earlier slate/green accent design:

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
- UI probe: `tests/ui/capture_desktop_screenshots.ps1` drove the real rebuilt exe through all 8 views at 850x603 + 1280x800, light + dark, populated/error/empty scenarios: 64 screenshots under `modern/dist/screenshots/desktop/`, window clamp and layouts verified visually; error banner shows Retry/Restart-core actions.
- Memory: `mem_bench.py --quick-idle --skip-electron --skip-native` desktop active idle 235.6 MiB (2p) vs. recorded 230.2–231.9 MiB: Flutter-embedder architectural footprint, no regression.

### Linux (WSL) real-machine results

- Build: `tools/build-linux.sh` clean; `libclashmodern_core.so` 8.68 MiB; Flutter bundle built from the fixed sources (tray_manager `app_indicator_new` deprecation warning is upstream).
- E2E: `core_flow.py` passed with **15 preference groups** (System Proxy correctly absent on Linux, per spec) and real subconverter; `general_flow.py` passed.
- Launch smoke: bundle binary ran under WSLg (`DISPLAY=:0`), window created, isolated home initialized (`settings.yaml`, `profiles/`, `logs/`, `tray-status.png`); process alive past 6 s. Screenshots skipped (no grim/ImageMagick in WSLg; Windows captures cover the identical widget tree).

### Not run this round

- `general_flow.py --system-proxy` (Windows): mutates the global proxy registry key while the live CFW instance is routing this machine's traffic; deferred.
- Loaded/tray/lightweight memory states: covered by the recorded baselines; only the quick idle check was re-run.

---


本文档记录 2026-12-20/21 的第二轮全平台测试：6 路并行 agent 实测（Android 双模拟器、Windows 双产品桌面、Electron 双版本 CDP、Linux/WSLg）+ 放射性源码扫描 + 全部构建产物的签名与功能验证。第一轮报告见 [test-report.md](test-report.md)（签名与隔离原则见上方第一轮报告）。

## 测试矩阵总览

| 平台/产物 | 测试方式 | 结果 |
| --- | --- | --- |
| ClashModern Android（双模拟器 emulator-5554/5556） | UI 自动化逐按钮 + 真实 profile 导入 + VPN 实测 | 46+ 项通过，8 个 bug（见下） |
| ClashModern Windows（runner/Release，含修复 DLL） | 逐页逐按钮坐标点击 + 截图 | 通过，2 个高优 bug（已定位） |
| Native Windows（runner/Release，含修复 bridge） | 同上 + 16 组设置全走查 | 通过 |
| Electron Classic / MIUIX（便携目录 CDP） | CDP 全按钮矩阵 + console 监听 | 46 PASS / 1 FAIL / 5 SKIP |
| ClashModern Linux（deb，WSLg GUI） | 启动 + 真实 legacy 导入 + 页面遍历 | 核心通过，视觉遍历环境受阻 |
| Native Linux（deb + cfw-bridge CLI） | 构建 + 协议冒烟 | 全过 |
| 真机（pudding / muyu） | 按用户指示排除，pudding 曾被短暂触碰已完整恢复 | 见"真机操作披露" |

## 一、Android 实测（emulator-5554 手机布局 / emulator-5556 平板横屏）

### 通过项（节选）

- 安装/冷启动（COLD 2.1-3.7s）零崩溃、零未捕获异常；上一轮的 traffic-totals 红色横幅确认已修复（两台设备全程无横幅）
- hub 六入口、Logs 页（标签/等级/清空）、General 页（网卡列表/Allow LAN/Log Level/Preview runtime/DNS Query/Script Test/GeoIP 对话框/TUN Settings/Mixin 编辑器）全部正常
- Core 页运行时正确显示 Mihomo v1.19.35；语言切换即时完整
- URL 导入真实 profile 成功；卡片菜单（编辑/差异/代理/规则/二维码/脚本）可用
- VPN 系统级链路：授权弹窗 → tun0 建立（MTU 9000 默认路由）→ 前台服务 → 核心加载 → 关闭回 Stopped

### 发现的 bug

| # | 严重度 | 问题 | 状态 |
| --- | --- | --- | --- |
| A-1 | ~~严重~~ → **假阴性更正** | 首报"VPN 数据面完全不通"（ping 丢包/出站 502）。第二轮用 logcat 桥 + adb forward 实测：**数据面正常**（gstatic 204 / google 200 / baidu 200）。原证据三项均为测试方法缺陷：sing-tun 不转发 ICMP；10.0.2.2 是模拟器虚拟地址、mihomo（被 addDisallowedApplication 排除）从物理网 dial 不可达；502 为当时节点选中状态的瞬态结果 | 关闭（更正） |
| A-2 | 高（已修复） | 本地文件导入按钮点击静默无反应（NoopPlatformShell.pickYamlFile 返回 null） | commit 8714948：Android 隐藏该按钮，空态文案改为指向 URL 导入 |
| A-3 | 高（已修复） | **Android 15+ 16KB page 设备 dlopen 失败**：全部 .so 为 4096 对齐（ELF header 实证）。修复：Go `-extldflags -Wl,-z,max-page-size=16384`、Rust `RUSTFLAGS`，构建内 llvm-readelf 断言。复检 6 个 .so 全部 0x4000（16384） | commit 8714948 |
| A-4 | 中（已修复） | mihomo 核心日志不可观测（JNI 进程 stderr 进 /dev/null），故障不可诊断。修复：cgo 桥把 log.Subscribe 事件转发 logcat（tag `ClashModernCore`） | commit 8714948 |
| A-5 | 中（待修） | "Random mixed port"开关不生效（恒 7890） | 跟进 |
| A-6 | 中（待修） | VPN 关闭后 7890 监听泄漏（两台复现） | 跟进 |
| A-7 | 中（已修复） | setAppPaused 死代码：灭屏后轮询不停耗电、VPN 撤销后 UI 永不同步 | commit 8714948：AppLifecycleListener 接线（Android 激进暂停/恢复，桌面保持窗口管理器行为） |
| A-8 | 中（已修复） | allowBackup 未关，coreSecret/订阅 URL 进云备份 | commit 8714948：allowBackup=false |
| A-9 | 低（已修复） | versionCode 恒 1 | commit 8714948：构建日期派生 |
| A-10 | 低（待修） | Script Test Docs 按钮、General 页 Mihomo/Home Directory 链接无响应 | 跟进 |
| A-11 | 信息 | IPv6 出厂默认 ON，产品需确认 | 待确认 |

### 真机操作披露

用户明确禁止后确认：pudding 曾被短暂测试（安装测试包→已卸载确认、push 1 个文件→已删除、UI dump ×4、截图 ×3、1 次点击落在用户正在使用的界面上→agent 发现后立即停止注入；检测到用户自有 VPN 运行后测试硬性叫停）。恢复动作：reverse 隧道撤除、force-stop、uninstall 确认、/sdcard 文件清理、存储用量与装前一致。muyu 被 MIUI 安装限制拒绝，零操作。最终状态：两台真机均无 ClashModern、无残留文件、用户自有 VPN 未被触碰。

## 二、Windows 桌面实测（ClashModern + Native）

### 核心验证

- **真实 legacy 8 订阅导入两产品全部通过**（今日 `134d37f` 修复的实测证据；含空格名 "Kitty Network" 正常、无控制字符残留）
- legacy 目录零写入（前后 SHA256 基线一致）

### 发现的 bug

| # | 严重度 | 问题 | 状态 |
| --- | --- | --- | --- |
| W-1 | 高（待修） | ClashModern legacy 导入把**过期格式 Country.mmdb** 播种进新 home（legacy 优先于 bundled 的拷贝顺序），mihomo 判 invalid 且自愈删除失败 → 首启核心必失败（"can't remove invalid MMDB"） | 跟进 |
| W-2 | 高（待修） | 大配置（591KB）冷启动子进程 91-207ms 被杀（进程监视复现两次）；同二进制/配置/home 手动运行正常，小配置正常，热重载回滚。疑似应用侧启动竞态 | 跟进 |
| W-3 | 中（待修） | 核心停止时设置修改静默丢失（Port 对话框 Save 不落盘、无报错）；Native 对照正常 | 跟进 |
| W-4 | 中（待修） | Log Level 对话框不回显当前值（永远高亮第一项） | 跟进 |
| W-5 | 低 | 失败横幅截断真实 fatal 行 + 日志混排；`repair-core` 未暴露到 UI；Native 断连时 gui.log 每秒刷噪音；空态文案桌面语境不当 | 跟进 |

### 通过项（节选）

模式切换、组/节点选择、延迟实测、卡片右键菜单、Logs 过滤/清空/录制、Connections 排序/暂停/搜索/关闭连接/Close All、Rules 过滤、Settings 分组走查（Native 16 组全覆盖）、语言双向切换、Port 持久化、最大化/托盘隐藏。按约定跳过：服务安装、TUN、订阅刷新、核心升级、Reset/Quit 类破坏性按钮。

## 三、Electron Classic / MIUIX CDP 实测

**46 PASS / 1 FAIL / 5 SKIP，全程 0 未捕获异常**，200+ 张截图，edition.json 位置纠正（asar 内部）。

关键验证：

- **控制字符订阅条目正常渲染**：合成 C1 脏数据卡（与真实 byte 5666 脏数据同源）在两版 Profiles 页可见、可选、无布局破坏——Electron（js-yaml）对脏 legacy 数据天然容错，与今日两产品修复的目标行为一致
- 8 个真实订阅（含 mojibake 化的 nanoPort 与 1.2PB subInfo）全部正常
- 系统代理开→注册表改写、关→逐字节还原；开机自启 Run key 创建/还原；模式切换/分组/节点/延迟/拖拽重排/文件拖入/删除确认（$select 拦截取证）/连接管理/Rules/16 组 Settings/20 开关翻转/主题/缓存清理/Core 三按钮/语言切换/窗口四态——全部通过

发现（均为上游 patched bundle 内，修复需 patch.py 锚点手术，列跟进项）：

| # | 严重度 | 问题 |
| --- | --- | --- |
| E-1 | 中 | 外观主题切换无效（Dark 不生效，两版一致；前置需先关 Follow System Theme——交互本身可议） |
| E-2 | 低 | core-stream 重连竞态：`Cannot read properties of undefined (reading 'status')`（renderer.js:610，各版 1 次） |
| E-3 | 低 | Script 模式无脚本配置时点击静默回落 Direct，无提示 |
| E-4 | 信息 | 导航 7 项无独立 Rules 页（`/home/rules` 回落 General）；关闭按钮=隐藏到托盘（stock CFW 设计） |

## 四、Linux / WSLg 实测

### ClashModern Linux（deb）

- `ClashModern.2026.12.linux-amd64.deb` 构建通过（cargo test 136+ 全绿、dpkg-deb xz）
- **GUI 实测**：解包运行，真实 legacy 8 订阅完整导入（`/tmp/cm-home2/profiles/` 8 yml + list.yml 磁盘证据）、cache.db/MMDB/GeoSite/托盘正常初始化、无崩溃——sanitize 修复在 Linux 实测生效
- **跨平台同源实锤**：旧 bundle 在 WSLg 复现了与 Windows 完全相同的 `invalid YAML ... position 5666` 启动失败，证明 dirty legacy catalog 问题跨平台、修复跨平台有效
- 视觉页面遍历受阻于 WSLg RAIL 自动化的三层环境问题（X 侧无实体窗口、SetForegroundWindow 限制、BitBlt 截到遮挡内容），标记环境受限而非产品缺陷；遗留截图见 `.build/test-run/linux-wslg/`

### Native Linux（deb + CLI）

- `CFW.Native.2026.12.linux-amd64.deb`（41.3 MiB）构建通过；bridge CLI 冒烟三 method（state/service-status/subconverter-status）JSON 帧完整、无孤儿进程
- 记录：bridge CLI 直调必须 `--home`（不读 CFW_NATIVE_HOME，那是 Flutter 端映射）

## 五、放射性源码扫描（Android / Linux 重点）

实锤发现（未在本轮修复、列入跟进项）：

| # | 平台 | 问题 |
| --- | --- | --- |
| S-1 | Android | ClashVpnService `onRevoke/onDestroy` 主线程同步 `nativeStop` 与 start 抢 `stateLock`——秒级持锁窗口内撤销 VPN 有 ANR 风险（机制实锤） |
| S-2 | Android | `startForegroundService` 与首个 startForeground 之间的失败路径（bind 失败返回值被忽略 → Dart 永久 busy；worker 排队又点 start → RemoteServiceException 风险） |
| S-3 | Android | Always-on VPN / 开机自恢复未实现（lockdown 模式重启后断网） |
| S-4 | Linux | bridge 无 signal 处理：SIGTERM 直接死，defer 清理链（proxy-off/子进程收割）全跳过 → 孤儿进程；子进程无 Pdeathsig |
| S-5 | Linux | 核心停止一律 SIGKILL，mihomo 无优雅下线（fakeip cache 刷盘窗口被跳过） |
| S-6 | Linux | HOME/XDG 未设时数据目录静默落 CWD（三处：Go appDirs、Rust autostart、Dart home） |
| S-7 | 双端 | 订阅 URL 含非 ASCII 域名时 Linux/Android 失败、Windows 成功（无 IDNA） |
| S-8 | 双端 | `interval`/`subInfo` 类型严格度分叉：Native（严格 int）拒绝带引号值，ClashModern（宽容）接受——同一脏数据两产品表现不同 |

验证干净的项：deb 依赖链（keybinder/appindicator/t64 替代）、RPATH `$ORIGIN/lib`、JNI 线程契约、x86_64 专属 .so、minSdk/clang wrapper 匹配、Windows 子进程 reap、PAC 端口/线程生命周期等（详见 agent 原始报告）。

实测盲区建议（优先级序）：16KB 模拟器镜像复测、always-on VPN+重启、start 竞态 RemoteServiceException 抓取、原生 GNOME 托盘恢复路径、灭屏耗电 batterystats、Linux TUN 无 NET_ADMIN 报错链路。

## 六、安全横切（本轮新增验证）

- 全部测试遵循隔离约束：live CFW 安装/服务/数据零触碰（`1796993576388.yml` 前后 SHA256 一致）、系统代理/Run key 测试后逐字节还原、模拟器 `pm clear` 恢复
- 真机操作已按用户指令永久排除并完成状态恢复（见"真机操作披露"）

## 七、产物清单（全部签名验证）

| 产物 | 大小 | 签名 |
| --- | --- | --- |
| `CFW.Mihomo.Classic.Setup.2026.12.x64.exe` | 143.5 MB | Valid（CHEN JIAQI / Certum） |
| `CFW.Mihomo.MIUIX.Setup.2026.12.x64.exe` | 143.4 MB | Valid |
| `CFW.Native.Setup.2026.12.windows-x64.exe` | 48.8 MB | Valid |
| `ClashModern.Setup.2026.12.windows-x64.exe` | 31.9 MB | Valid |
| `ClashModern.2026.12.android.apk`（+3 split） | 245 MB | Layerfield LLC Android |
| `CFW.Native.2026.12.linux-amd64.deb` | 41.3 MiB | sha256 清单 |
| `ClashModern.2026.12.linux-amd64.deb` | 构建通过 | sha256 清单 |

## 八、已知跟进项汇总（按优先级）

1. W-1：Country.mmdb 播种校验（ClashModern 首启失败主因之一）
2. W-2：大配置冷启动进程被杀竞态
3. A-5/A-6：Random mixed port 失效、7890 关闭泄漏
4. W-3/W-4：核心停止时设置静默丢失、Log Level 回显
5. S-1/S-2：Android 线程模型（onRevoke ANR、startForeground 竞态）
6. S-3：Always-on VPN
7. S-4/S-5：Linux signal 处理与优雅停机
8. S-6/S-7/S-8：HOME 兜底、IDNA、interval 类型分叉
9. E-1/E-2：Electron 主题切换、core-stream 异常（patch.py 手术）
10. A-10：Android 残余无响应按钮
