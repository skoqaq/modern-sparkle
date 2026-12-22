# 交接文档

## 2026-12-23

本轮覆盖：仓库目录重组与 Git 规范、字体/图标统一、签名缓存与描述对齐、MaxMind Basic Auth + MMDB 校验、安装器自动关闭进程、AI 技能环境接入，以及 ClashNative 共享目录评审修复（最后一项未提交）。

### 1. 仓库目录重组（`ebb780b`）

- `electron/` → `ClashElectron/`、`Native/` → `ClashNative/`、`modern/` → `ClashModern/`；产物集中到 `dist/{ClashElectron,ClashNative,ClashModern,Subconverter}/`（各带 `SHA256SUMS.txt`）；`CODE_REVIEW/HANDOVER/TEST_REPORT` 移入 `docs/`；新增 `.gitattributes`/`.editorconfig`；全部构建/打包/签名/测试脚本同步更新路径。
- 注意：Flutter `test`/`build` 的 `cnativeapi` native-assets hook 经 `vswhere` 找 MSVC，注册的 Build Tools 实例指向旧 `Native\.build\msvc` 路径——临时建 `Native → ClashNative` junction 供 Flutter 运行后移除（见 Environment gotchas）。

### 2. 字体与图标（`517e54e`、`e3ea4bc`）

- 三产品统一：MiSans（可变字重）主字体 + TwemojiMozilla emoji 回退；Electron 打包新增 `fonts/TwemojiMozilla.ttf` 与 `CFW Emoji` `@font-face`，英文模式同样生效。
- ClashModern 图标全部换为蓝底白菱形（Windows ico 多分辨率、Android 全部 mipmap、托盘生成器 icon-only 时透明背景）。

### 3. 签名（`d4e91d3`、`1829b48`、`8fe389e`）

- Authenticode `/d` 描述按产品对齐：`Clash Electron Classic/MIUIX`、`Clash Native`、`Clash Modern`。
- `sign-bundle.ps1`：PE 走 `win-sign-helper`（内容寻址缓存 `.build\sign-cache`），`.ps1` 直接走 signtool（helper 的 `.ps1` 分支有 null `-FilePath` bug）。
- `package.py` 支持 `CFW_REUSE_BRANDED=1` 复用已品牌化签名 exe；`build-inno.ps1` 在 `general-{Edition}.ps1` 去签正文一致时复用。Certum SimplySign 额度有限，勿重签未变更文件。

### 4. Understand-Anything / MMDB（`1277c96`、`b696c30`）

- MaxMind 新版 `account_id:license_key` 走 Basic Auth permalink；纯 `license_key` 查询参数兼容保留（Rust `geo.rs` + Go `geo.go`）。
- `engine.rs` 启动拷贝 `Country.mmdb` 前校验 MaxMind magic，坏文件不再阻塞启动。

### 5. 安装器（`f27d130`）

- 三个 Inno 安装包在 `PrepareToInstall` 阶段调用共享的 `CloseInstallDirProcesses`：先停指向目标目录的产品服务，再对目录内进程先 `CloseMainWindow` 后强制结束——解决覆盖安装时"无法自动关闭所有应用程序"弹窗。

### 6. AI 技能环境

- `~/.agents/skills` 安装：mattpocock 子集（`handoff`、`grill-with-docs`、`improve-codebase-architecture` + 依赖 `grilling`/`domain-modeling`/`codebase-design`）与 Understand-Anything 10 个 `understand*` skill；仓库内新增 `.opencode/agents/reviewer.md` 只读审查子智能体与三份产品级 `AGENTS.md`（`66b3cd2`）。
- Understand-Anything 实机坑：官方安装器不构建插件，需 `pnpm install --frozen-lockfile` + `pnpm --filter @understand-anything/{core,skill} build`；Windows 下经 junction 路径调用 `check-core-build.mjs` 会因 ESM main-guard 静默跳过，校验要走真实路径；4 文件 demo 全流程实测通过（7 节点/13 边/3 层/5 步 tour/4 lessons）；`understand-dashboard` 的 viewer 受 npm 策略拦截、本地 Vite fallback 在 Node 26 下崩溃，graph 本身不受影响。

### 7. ClashNative 共享目录评审修复（未提交，基于用户 catalog_sync WIP）

- `isDirLink` 只判最后一级组件，祖先 junction/symlink 不再误判为已链接；新增 `TestIsDirLinkIgnoresAncestorLinks`。
- 首启链接与 `profilesLinkInfo`/`linkDefaultProfiles` 改用 `legacyProfilesDir`（兼容 portable 根目录直放 `list.yml`）；新增 `TestLegacyProfilesDirPrefersPortableRoot`。
- `mergeMissingProfiles` 改走 `writeMergedCatalog`（digest 对比 + `threeWayMergeCatalog` rebase），并发写入不再被直接覆盖；扩展 `TestMergeMissingProfilesAndLink` 覆盖 rebase 场景。
- `go test ./...`、`go vet`、`gofmt` 全绿。架构评审 HTML 报告存档：`docs/architecture/2026-12-23-clashelectron-review.html`。

## 交接文档（2026-12-08）

本文记录 2026-12-08 轮次的工作范围、已验证与未验证边界，以及后续需要注意的事项。仓库约定以 `AGENTS.md` 为准，本文只记录本轮新增的事实。

## 1. 本轮改动（文件级）

### 1.1 解除 PowerShell 7 强制依赖

终端用户机器只有 Windows PowerShell 5.1，因此随包运行的脚本与调用方全部改为运行时解析 shell（pwsh 7 → `System32\WindowsPowerShell\v1.0\powershell.exe`），并统一附加 `-ExecutionPolicy Bypass`。

| 文件 | 改动 |
|---|---|
| `electron/general-windows.ps1` | 移除 `#Requires`；`ConvertFrom-Json -AsHashtable` 改为手动转换为哈希表；新增 `Get-CfwShell`；提权子进程添加 `-ExecutionPolicy Bypass`；服务目录副本不存在时回退到当前脚本；终端项接受 `PowerShell`；允许由应用传入 cores 根目录 |
| `electron/maintenance.ps1` | 移除 `#Requires`；`TrimEndingDirectorySeparator` 替换为 `Test-CfwSameDirectory`；`catch [HttpResponseException]` 改为按状态码判断（5.1 抛出 `WebException`）；三参 `File::Move` 改为先删后移 |
| `electron/sign.ps1`、`Native/tools/service.ps1` | 移除 `#Requires`，提权改为运行时解析 shell |
| `electron/runtime.cjs`、`electron/patch.py` | 运行时解析 shell；菜单文案 `PowerShell 7` → `PowerShell`；原版 `powershell.exe` 调用改为 `CfwShell` |
| `Native/bridge/process_windows.go` / `process_unix.go` | 新增 `windowsShell()` |
| `Native/bridge/operations.go`、`tap.go` | junction 与 TAP 出站网卡查询改用 `windowsShell()` |
| `Native/system/src/service.rs` | 新增 `shell()` 回退 |
| `Native/desktop/lib/general.dart` | 新增 `windowsShell()`；调用加 Bypass；防火墙请求带上真实 cores 根目录 |

### 1.2 防火墙条目的发布者与图标

Windows 安全中心的防火墙列表从程序文件读取发布者与图标，上游 `mihomo.exe` 没有版本资源和图标。

- 新增 `electron/brand-core.ps1`：写入 CompanyName（取自签名证书）、ProductName、FileDescription、InternalName、OriginalFilename、内核版本和图标，并校验结果。
- 接入 `electron/prepare.sh`（Electron）与 `Native/tools/package-windows.ps1`（Native，参数 `-Rcedit`）。
- **重要：** rcedit 改写已签名文件后 signtool 会报 `0x800700C1`，所以脚本先执行 `signtool remove /s` 剥离旧签名，再由既有签名步骤重签。
- 效果：安装包内的 `mihomo.exe` 不再与上游逐字节相同（下载仍由 `electron/prepare.sh` 校验哈希）。

### 1.3 版本号规范

- 对外版本固定 `YYYY.mm`（AppVersion、安装包文件名、pubspec、bridge/Dart 显示版本）。
- 内部 versionCode 为构建时刻的 `yyyymmdd-hhmmss`，写入安装包 `VersionInfoTextVersion`（setup exe 的 FileVersion 文本）。Electron 由 `electron/package.py` → `electron/build-inno.ps1 -VersionCode`；Native 由 `package-windows.ps1` 传 `/DVersionCode=`。两个 `installer.iss` 在缺少该 define 时直接报 `#error`。

### 1.4 标准轴 4 个严重问题

| 问题 | 修复 |
|---|---|
| 请求超时错配（UI 90s vs 内核下载 3 分钟） | `bridge.dart` 按方法分级超时（`update-core`/`update-mmdb` 10 分钟），超时回调 `onTimeout` 触发重同步，并跳过 `state`/`service-status`/`profile-times` 避免自持重试链 |
| `Bridge.start()` 非幂等，Retry 会重复 spawn | `start()` 幂等，子进程退出或 spawn 失败时清理 `_starting`；`main.dart` 重试前取消旧定时器 |
| Go 裸类型断言 + panic 被 `sentry.Recover()` 吞掉后静默退出 0 | `connection_view.go` 三处改安全断言；新增 `safeDispatch` 单请求 panic 恢复；主循环 panic 改为打印堆栈并 `os.Exit(3)` |
| `poll()` 错误永久静默、窗口隐藏后停止轮询 | 失败始终记录最新错误；移除 `hidden` 提前返回（隐藏状态下增强托盘的速率仍能刷新） |

### 1.5 UI 对齐与尺寸

- `Native/desktop/lib/preferences.dart`：`toggleControl` 改为右对齐轨道、`preferenceLink` 去掉尾部内边距，Settings 页控件右边缘统一。
- `electron/common.css`：Classic 版顶栏改为随内容区宽度（`position:static; flex:none; width:100%; padding:12px 24px`），输入框 `width:100%`，窄容器同步降到 16px，消除与卡片网格的错位。
- `Native/desktop/lib/main.dart`：最小窗口由 680×480 改为 **850×603**，与原版 0.20.21 一致（`cfw-main.js` 的 `minWidth: 850 / minHeight: 603`；Electron 版一直继承该值，`patch.py` 未改）。

### 1.6 工具链

- Windows：`Native/.build/windows-sdk`（Go 1.27.4 + rustup stable 1.100.1 MSVC，1.8 GB，官方 SHA256 已校验，未改 PATH）。
- WSL：`rustup default stable` 已设置（之前没有默认工具链）；**`libkeybinder-3.0-dev` 仍未安装**（需 sudo）。
- `AGENTS.md` 已同步：shell 约定、内核品牌化、版本规范、vendored SDK、Windows/Linux 工具链用法、最小窗口约束。

## 2. 已验证

- `go vet ./...`：仅剩一条既有问题（`general_test.go:48` 复制含锁的 `Engine`），本轮改动的文件全部通过。
- `go test ./...`：`cfw-native/bridge` 与 `scripttest` 全绿。
- 用新编译的 bridge 重新运行 `core_flow.py`（33 个方法，含 `link-folder` 的 junction 路径）与 `general_flow.py`（DNS、Script Test、内核版本、端口、LAN、IPv6、日志、TUN 偏好、Mixin、GeoIP）：全部通过。
- `flutter test`：9/9 通过；`dart analyze`：仅 2 条既有弃用提示。
- `windows-layout.ps1`：7 个页面在 200% DPI 下分隔线逐页一致、页头哈希互异、关闭按钮收进托盘（默认尺寸，两轮）。
- 像素实测：Native Settings 控件右边缘修复前 15/18/23.5–25.5 逻辑像素，修复后分段选择器、输入框、开关均为 15；Electron Classic 顶栏与卡片网格右边缘同为 x≈1660（2x）。
- 最小尺寸钳制：请求缩到 600×400，窗口保持 850×603 逻辑像素，并已在该尺寸下采集 7 页截图（`Native/.build/ui-probe/native-clamp/`）。
- PowerShell 5.1：`electron/general-windows.ps1` 与 `Native/tools/service.ps1` 解析通过并在 5.1 上实际运行（`FirewallStatus` / `service-status` 均返回 `false`）。
- 内核品牌化链路：剥离签名 → rcedit → 签名 = `Valid`，`Company=Moecloud Information (Shanghai) Co Ltd / Product=CFW Native Core / Version=1.19.34`，图标哈希已变化。

## 3. 未验证 / 待办

1. **需要管理员权限的变更类按钮**（防火墙增删、TAP 安装卸载、服务安装卸载）未完成端到端验证。只读路径已验证，脚本在 PowerShell 5.1 与 pwsh 7 下可运行。如需验证，执行以下命令（会触发 UAC 提示，并安装与移除 `CFWNativeMihomo`）：
   ```
   pwsh -NoProfile -File Native/tests/windows-service-ui.ps1 -Work <dir> -Output <dir>\out -Installed <Release 目录>
   ```
2. **Electron 需要重建**（`bash electron/prepare.sh`，会清 `.build/base` 与 `.build/runtime` 并重新下载/签名），才能把 Classic 的 CSS 修复与内核品牌化带进安装包。
3. **本机 CFW 配置被意外修改**：一次 Electron 隔离验证中，`USERPROFILE`/`APPDATA` 覆盖未生效，探针读写了真实的 `~/.config/clash`。`config.yaml` 被改写（controller 端口与 secret 现在属于已终止的探针内核），`profiles/list.yml` 被重写但条目、`selected` 与 `index: 2` 都在，`profiles/*.yml` 与 `cfw-settings.yaml` 未改动。重启 CFW 或在 CFW 中切换一次设置可重新生成 `config.yaml`；随后确认订阅列表与当前选中项。
4. TUN/TAP：wintun 0.14.1 与 mihomo 1.19.34 均为最新；`go-tun2socks` 上游（eycorsican）2021 年已归档，继任项目为 `xjasonlyu/tun2socks` v2.7.0，但 CLI 不同；**TAP 驱动 9.23.2 落后 OpenVPN tap-windows6 9.27.0，且缺少 CVE-2024-1305 修复**。三者均未单独固定哈希（组件提取自 CFW 0.20.21 安装包），升级需新增下载步骤与哈希校验；TAP 驱动升级必须附带新的 WHQL `.cat`。mihomo 内建 TUN 已覆盖 TAP 能力，TAP 仅对 `dns.listen: 0.0.0.0:53` 且无 `tun` 段的旧 profile 有意义。
5. Electron 体积（研究结论，未实施）：安装包 190.7 MB，安装后约 514 MB。安全项约 −85 MB：只留 `en-US`/`zh-CN` 语言包（−47 MB）、剔除 asar 中运行时零引用的 `prettier`（−10.7 MB）与 `@vue/compiler-sfc`+`@babel/*`（−6 MB）、`moment` 只留 en/zh-cn、压缩 `moon_cake.png`、用自研 service-host 取代 WinSW（−18 MB）、退役 TAP 资产（−3.5 MB）。激进项：移除 `dxcompiler`/`vk_swiftshader`/`vulkan-1`/`ffmpeg`（−34 MB，牺牲 GPU 与媒体回退）、安装包压缩 `lzma2/fast` → `max`（−5~10%）。
6. Android：可行但需重写桥接层。推荐采用 CMFA 的 cgo `//export` + JNI 路线（Go 侧约 700–800 行），先以 1–2 周的 spike 验证 `libclash.so` + VpnService 最小链路；`window_manager`/`tray_manager` 无 Android 实现，Rust helper 整体不再适用；Android 10+ 禁止执行数据目录内的可执行文件。CMFA 为 GPL-3.0：可以参考其架构，复制其 tun/JNI 层代码会触发 GPL 传染。
7. 已知 UI 遗留问题：Connections 空态整片空白、无提示；Native 没有统一间距常量（存在大量零散的 `EdgeInsets`）；`main.dart:1212` 的 `pad = box.maxWidth < 550 ? 14.0 : 35.0` 窄分支在最小尺寸对齐后已成为死代码。
8. 服务模式：原版安装对话框提供 `schtasks(recommended)` 与 `winsw` 两种方式；Electron 用 WinSW，Native 用自研 SCM 服务（`cfw-system service-host` + `service.ps1`），两个产品都没有 schtasks 路径。

## 4. 注意事项与已知约束

- **Electron 环境变量隔离无效**：`USERPROFILE`/`APPDATA` 覆盖对 Electron 的 home 解析无效，探针会读写真实的 `~/.config/clash`。不要在 Electron 上以这种方式运行 GUI 探针；Native 的 `CFW_NATIVE_HOME`/`CFW_LEGACY_HOME` 是有效的隔离方式。
- **Python 在中文 Windows 上默认使用 cp936**：`Native/tests/*.py` 用 `write_text` 写含中文的夹具会导致 bridge 报 `yaml: invalid leading UTF-8 octet`。运行测试必须设置 `PYTHONUTF8=1`（脚本本身尚未显式指定编码）。
- **rcedit 与已签名文件**：必须先执行 `signtool remove /s`，否则签名报 `0x800700C1`。
- **vcvars64.bat** 必须从其所在目录调用（`cd /d ...\VC\Auxiliary\Build && vcvars64.bat`），以绝对路径直接 `call` 会报“找不到路径”。
- **最小窗口**：`pad` 的窄分支（pane < 550）会让卡片右边距塌陷到约 1 逻辑像素，因此不要将最小尺寸调回 680×480。
- GUI 探针脚本在 `.build/ui-probe/`（`native-min.ps1` 用进程窗口枚举定位真实窗口，比 `MainWindowHandle` 可靠）。

## 5. 复现验证的命令

```bash
# Go
cd Native/bridge && "D:/gerenxiangmu/clashforwindows/Native/.build/windows-sdk/go/bin/go.exe" test ./...

# 功能流（需 UTF-8；<dir> 内需 cfw-bridge.exe / mihomo.exe / cfw-system.exe / Country.mmdb）
PYTHONUTF8=1 python Native/tests/core_flow.py <dir> --windows
PYTHONUTF8=1 python Native/tests/general_flow.py <dir> <work>

# Flutter
cd Native/desktop && "D:/gerenxiangmu/clashforwindows/Native/.build/windows-toolchain/sdk/flutter/bin/flutter.bat" test

# Windows 构建（MSVC 环境 + vendored Flutter）
cmd /c "D:\gerenxiangmu\clashforwindows\Native\.build\build-win.bat"

# 布局校验（会接管鼠标）
pwsh -NoProfile -File Native/tests/windows-layout.ps1 -App <Release>\cfw_native.exe -Output <out>
```

## 6. 2026-12-11 更新（订阅修复、增强特性、本地 subconverter 与体积/签名打包）

### 6.1 订阅拉取与代理回退
- **根因**：CFW `0.20.21` 渲染层使用 `axios` XHR adapter，Chromium 会丢弃被视为受限请求头的 `User-Agent`，导致发往订阅端点的实际请求头为 `ClashforWindows/0.20.21`；部分环境下代理链路异常，拉取返回 `HTTP 200 OK + Content-Length: 0` 并覆盖本地 YAML。
- **修复**：Electron（`electron/subscription-fetch.cjs`、`electron/patch.py`）与 Native（`Native/bridge/profiles.go`、`scripts.go`）均已对齐：默认 `User-Agent: clash.meta`、忽略大小写合并全局与订阅级请求头、`X-CFW-Proxy: direct` 与回环代理直连/空响应直连重试、0 字节/空白响应保护（不覆盖现有配置）、UTF-8 BOM 与非法 UTF-8 容错、健壮 `Content-Disposition` 文件名解析，以及 `Profile-Update-Interval` 钳位（`0..8760` 小时）。

### 6.2 上游审计与非侵入增强（未改 mihomo 源码）
- **组件版本核对**：`MetaCubeX/mihomo v1.19.34`、`OpenVPN/tap-windows6 9.27.0`、`wintun.dll 0.14.1`、`MetaCubeX/subconverter v0.9.2` 均已纳入构建管线，未修改 `mihomo` 核心源码。
- **融入改进**：
  - **FlClash (#3195 / #3200)**：UTF-8 BOM/非法字符容错、解析稳健性、`Native/desktop/lib/main.dart` 窗口背景色随主题同步。
  - **Sparkle (#26)**：空响应防护、间隔钳位；`Native/desktop/lib/activity_pages.dart`（Connections / Logs 右键快速添加规则至当前 Profile 及 Connection Info 添加规则按钮）、`electron/panel.cjs` + `electron/patch.py`（Electron 对应右键添加规则与 Flush DNS）。
  - **Mihomo (#3603 与 DNS 最佳实践)**：`Native/bridge/general.go` 与 `electron/patch.py` 在 TUN 模式下保留/补全 `default-nameserver` 与 `proxy-server-nameserver`，新增 `watchBootInterface()` 监听开机后默认接口变化；`Core` 页与托盘/工具栏补充 `Flush FakeIP` 与 `Flush DNS`（`clear-dns`）；`Native/desktop/lib/main.dart` 修复 `logScroll` 重复释放。

### 6.3 本地 subconverter 与优化版 sub-web 前端
- 集成 `MetaCubeX/subconverter v0.9.2` 到 `subconverter/`，由主程序按需启停并绑定 `127.0.0.1`：Electron 通过 `electron/subconverter.cjs`，Native 通过 `Native/bridge/subconverter.go` 与 `Native/desktop/lib/core_page.dart`。
- 从 `D:\gerenxiangmu\sub-web-master` 复制并改造构建至 `sub-web/`，产出静态资源部署于 `subconverter/web/`（原 `sub-web-master` 未改动）；`subconverter/pref.toml` 与 `subconverter/config/ACL4SSR_Local_Full_NoAuto.ini` 默认输出纯内联 Clash/Mihomo YAML（含 bundled `ACL4SSR/Clash`、`ClaudeAI.list`、`Gemini.list`、`x.ai`/`grok.com`，无 `proxy-providers` / `rule-providers`）。
- 实测：`sub-web` `tests/subscription-workflows.test.mjs` `28/28` 通过；`vite build` 通过；本地 `subconverter.exe` `/version`、`/`、`/sub` 生成 416,264 字符内联 YAML 并通过 `mihomo.exe -t` 校验。

### 6.4 Shell/终端回退与体积压缩
- `electron/general-windows.ps1` 修复 `Get-CfwShell`（PS 5.1 下仍检测 `ProgramW6432`/`ProgramFiles` 的 `pwsh.exe`），终端打开回退链 `wt.exe → pwsh → powershell.exe → cmd.exe` 并注入代理环境变量；`Native/bridge/process_windows.go` 与 `operations.go` 同步补全 `ProgramW6432` 与 `cmd.exe /c mklink /J` 回退。
- **体积优化**：Electron 构建排除未引用的 `LICENSES.chromium.html`、`electron_wer.dll`、`dxcompiler.dll`、`vk_swiftshader*`、`vulkan-1.dll`、`default_app.asar`、多余 locale 与旧 clash/tap 安装包，`electron/package.py` 在复制 `app` 时过滤 `prettier`、`@vue/compiler-sfc`、`@babel`（除 `runtime`）、多余 `moment/locale` 与测试/文档/`*.map`/`*.d.ts`；`Native/system/Cargo.toml` 启用 `opt-level = "z"`、`lto = true`、`strip = true`、`panic = "abort"`；Windows Inno Setup 启用 `lzma2/max`，Linux `.deb` 启用 `dpkg-deb -Zxz -z9`。

### 6.5 构建产物、签名、校验和与验证状态
- **Electron 安装包**（`dist/SHA256SUMS.txt` 已通过 `sha256sum -c`）：
  - `dist/CFW.Mihomo.Classic.Setup.2026.12.x64.exe`：`145,982,856` 字节（139.22 MB，原基线 190.7 MB）；Authenticode `Valid`（`074C16A79C04B5B6A6B115DD7970424541923C25`，DigiCert 时间戳）。
  - `dist/CFW.Mihomo.MIUIX.Setup.2026.12.x64.exe`：`145,975,992` 字节（139.21 MB）；Authenticode `Valid`（`074C16A79C04B5B6A6B115DD7970424541923C25`，DigiCert 时间戳）。
  - 解包目录估计：`.build/runtime-stage` 365.93 MB + `Classic-*.asar` 47.43 MB ≈ 413.36 MB（已含本地 `subconverter.exe` 与 `sub-web`，低于原 ~514 MB 基线）。
- **Native 产物**（`Native/dist/SHA256SUMS.txt` 与 `.deb.sha256` 均通过 `sha256sum -c`）：
  - `Native/dist/CFW.Native.Setup.2026.12.windows-x64.exe`：`51,432,624` 字节（49.05 MB）；Authenticode `Valid`（`074C16A79C04B5B6A6B115DD7970424541923C25`，DigiCert 时间戳）。（Release UI 53.56 MB，Windows Components 81.83 MB）
  - `Native/dist/CFW.Native.2026.12.linux-amd64.deb`：`45,977,864` 字节（44M），附带 `.deb.sha256`。
- **非提权自动化验证（全部通过）**：`go test ./...`（Linux & Windows）、`cargo test --locked`（2/2）、`flutter test`（9/9）、`flutter analyze --no-fatal-infos`（改前 0 错/警告，后续仅 1 行 label 调整并通过 `flutter test` 9/9 及 Release 编译）、`core_flow.py --windows`、`general_flow.py`、`electron/subscription-fetch.cjs` 单测、以及在线 `Clash for Windows.exe` / `clash-win64.exe`（PID `29540`）与用户配置 `1796993576388.yml`（SHA256 `8B708E54E9FFCCA60CBEF65E5D5211B53DA67A1D258022A6AEC28FDF6404542D`）完好未动。
- **已完成的 UAC 提权端到端验证**：[launch.ps1](file:///D:/gerenxiangmu/clashforwindows/Native/.build/uac-qa/launch.ps1) / [run-admin-qa.ps1](file:///D:/gerenxiangmu/clashforwindows/Native/.build/uac-qa/run-admin-qa.ps1) 全部 8 项已在同一份构建系列中验证：活跃桌面会话（04:05）确认 `windows-service-ui` 通过（`WindowHiddenMs=376, ProcessExitMs=377`），关闭 UAC 后后台运行（05:03）`silent-install-cfw-native`、`signatures-and-catalog`、`firewall-ps51`、`firewall-pwsh7`、`tap-install-ps51`、`standalone-subconverter-and-mihomo`、`core-flow-service` 7/8 通过，`windows-service-ui` 后台日志 3 轮桥接与隐藏恢复全部通过，`PrintWindow` 捕获空白图像由无人值守息屏导致，且 `postCheck` 全部归零、`liveCfwUnchanged: true`（详见第 7 节最新结果）。
  ```powershell
  pwsh -NoProfile -File D:\gerenxiangmu\clashforwindows\Native\.build\uac-qa\launch.ps1
  ```

## 7. 2026-12-12 更新（Subconverter 独立分包、Electron 白屏根因修复、启动提速与全量实机 E2E）

### 7.1 Subconverter + sub-web 独立分包与按需自动发现
- 按“不打入主安装包、跨端编译一次”的要求拆分：
  - 新增 `electron/package-subconverter.ps1`，产出独立压缩包（不再打包进 Electron `Classic`/`MIUIX` 或 Native Windows/Linux 安装包）：
    - `dist/CFW.Subconverter.2026.12.windows-x64.zip`（`3,762,934` 字节 / 3.59 MiB）：内含 Authenticode 已签名的 `subconverter.exe`、`start-subconverter.ps1`（PS 5.1 兼容，已签名 `074C16A79C04B5B6A6B115DD7970424541923C25` + DigiCert 时间戳）、`start-subconverter.cmd`、`pref.toml`、`base/`、`config/`、`rules/`、`web/`。
    - `dist/CFW.Subconverter.2026.12.linux-amd64.tar.gz`（`3,429,851` 字节 / 3.27 MiB）+ `.sha256`。
  - `electron/prepare.sh`、`electron/installer.iss`（排除 `\resources\subconverter`）、`Native/tools/package-windows.ps1`、`Native/tools/package_linux.sh` 全部移除内嵌 subconverter。
  - `electron/subconverter.cjs` 与 `Native/bridge/subconverter.go` 改为自动探测外部路径：`CFW_SUBCONVERTER_DIR`、`%LOCALAPPDATA%\CFW-Subconverter`、`%ProgramFiles%\CFW Subconverter`、Linux `/opt/cfw-subconverter` / `~/.local/share/cfw-subconverter` 及可执行文件同级目录（同时校验 `pref.toml` 与平台二进制存在）。

### 7.2 Electron 白屏根因定位与修复
- **根因 1**：`electron/package.py` 的 `drop_pkgs` 误删了 `re2js`，而 `electron/connections.cjs` 首行依赖 `re2js`（`renderer.js` 启动即加载）。
- **根因 2**：`electron/package.py` 原来在 `node_modules` 下递归剔除所有名为 `doc` 的目录，导致 `yaml/dist/doc/directives.js` 丢失，启动实机报 `Uncaught Error: Cannot find module '../doc/directives.js'`。
- **修复**：`drop_pkgs` 保留 `re2js`、`tunnel`、`@vscode/sudo-prompt`；`drop_dirs` 改为仅在包根目录层级过滤；在 `package.py` 内加入基于 `createRequire` 的运行时 `audit_js` 检查（`Classic` 与 `MIUIX` 均输出 `ASAR require audit passed: 3850 entries, 28 modules loaded`）。

### 7.3 Electron 与 Native 启动/加载优化
- **Electron**：`electron/patch.py` 在 `BrowserWindow.webPreferences` 启用 `v8CacheOptions: "bypassHeatCheck"`；将样式表注入提前至 `</head>`；使用 `rolldown` `minifySync`（仅去空白，`compress: false, mangle: false`）压缩 `renderer.js`（`5,879,746 -> 3,273,088` 字节）与 `main.js`（`67,199 -> 31,950` 字节）并执行 `node --check`；`electron/brand.ps1` 针对 Defender 短暂占用添加 5 次重试。实机冷/热启动：Classic `3477.1 ms` / `2846.4 ms`，MIUIX `4002.5 ms` / `3600.3 ms`。
- **Native**：
  - `Native/bridge/core.go`：冷启动跳过重复的 `mihomo -t` 预检与双次 4.1 MB MMDB 加载（热重载保留预检），轮询退避降至 `20ms`，`restoreChoices` 并行化。
  - `Native/bridge/main.go`：`state` RPC 直接内联返回 `subconverter` 状态。
  - `Native/desktop/lib/main.dart`：`main()` 提前初始化 `Bridge` 并与 `windowManager` 并发启动；`Future.wait` 并行加载首屏数据；托盘与快捷键注册异步非阻塞执行。实机冷启动完成（`native-e2e.py`）`292.8 ms`。

### 7.4 最新产物尺寸、签名与校验和（2026-12-12）
| 产物 | 字节数 / MiB | 签名 / 校验状态 |
|---|---|---|
| `dist/CFW.Mihomo.Classic.Setup.2026.12.x64.exe` | `143,263,016` (136.63 MiB) | Authenticode `Valid` (`074C16A7...`)；`SHA256SUMS.txt` OK |
| `dist/CFW.Mihomo.MIUIX.Setup.2026.12.x64.exe` | `143,231,224` (136.60 MiB) | Authenticode `Valid` (`074C16A7...`)；`SHA256SUMS.txt` OK |
| `dist/CFW.Subconverter.2026.12.windows-x64.zip` | `3,762,934` (3.59 MiB) | `SHA256SUMS.txt` OK |
| `dist/CFW.Subconverter.2026.12.linux-amd64.tar.gz` | `3,429,851` (3.27 MiB) | `.sha256` & `SHA256SUMS.txt` OK |
| `Native/dist/CFW.Native.Setup.2026.12.windows-x64.exe` | `48,742,000` (46.48 MiB) | Authenticode `Valid` (`074C16A7...`)；`SHA256SUMS.txt` OK |
| `Native/dist/CFW.Native.2026.12.linux-amd64.deb` | `43,240,064` (41.24 MiB) | `.sha256` & `SHA256SUMS.txt` OK |

- Electron 阶段参考体积：`.build/runtime-stage` `374,975,998` 字节（357.60 MiB）；最新 ASAR `Classic` `48,171,340` 字节 / `MIUIX` `48,171,388` 字节（各 45.94 MiB）。

### 7.5 实机端到端验证汇总（除自定义 User-Agent 外全项覆盖）
- **Electron 双版本（Classic + MIUIX）**：`.build/electron-qa/run-electron-e2e.mjs` 使用 `innounp.exe` 解包安装包并以 `data/` 便携模式 + `--user-data-dir` + `--remote-debugging-port` 完全隔离实机运行。两版均 `passed: true`：零白屏、零未捕获异常、零 GPU/DLL 错误、未打包 `resources/subconverter`、7 个路由渲染正常、中英文切换正常、空响应防护正常、BOM+`Content-Disposition`+`Subscription-Userinfo` 订阅导入正常、`re2js` 正则筛选正常、Mihomo 混合端口 HTTP 代理实流量正常、配置校验 / Flush FakeIP / Flush DNS 正常、`CFW_SUBCONVERTER_DIR` 外部启停与 `/version` / web UI / `/sub` 415,890 字符 YAML 转换正常、热重启正常。
- **Native（Windows + Linux 交叉单测）**：`go vet ./...` 与 `go test ./...` 通过，`cargo test --locked` 2/2 通过，`flutter analyze --no-fatal-infos` 0 错误、`flutter test` 9/9 通过，`core_flow.py --windows` 与 `general_flow.py` 通过，`Native/.build/native-e2e.py` 全功能实机通过（`coldBootMs: 292.8`，`subYamlChars: 405762`）。
- **Native 提权 UAC 套件（`Native/.build/uac-qa/launch.ps1`）**：在去除了内嵌 subconverter 的 `CFW.Native.Setup.2026.12.windows-x64.exe` 上，05:03 无人值守运行 7/8 通过（`silent-install-cfw-native`、`signatures-and-catalog` 16 个自有文件 + `resources.cat=Valid`、`firewall-ps51`、`firewall-pwsh7`、`tap-install-ps51` `9.27.0.0`、`standalone-subconverter-and-mihomo` `yaml=416227 chars; mihomo -t OK`、`core-flow-service`、`postCheck` 全净且 `liveCfwUnchanged: true`）；`windows-service-ui` 在无人值守后台息屏时 `PrintWindow` 捕获空白图像，而其服务/GUI 日志全部完成 3 轮周期，且该用例此前在 04:05 活跃桌面下已实测通过（`WindowHiddenMs=376, ProcessExitMs=377`）。
- **线上隔离完整性**：当前运行的 `Clash for Windows.exe`（PID `25508, 26124, 26184, 26296`）、`clash-win64.exe`（PID `29540`）与 `C:\Users\Kare\.config\clash\profiles\1796993576388.yml`（`427,268` 字节，SHA256 `8B708E54E9FFCCA60CBEF65E5D5211B53DA67A1D258022A6AEC28FDF6404542D`）全程未受任何影响。


