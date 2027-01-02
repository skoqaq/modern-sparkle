# 交接文档（2027.01.001）

本文反映 `2027.01.001` 发布线的仓库结构、版本基线、近期里程碑与不变量。仓库级开发约定以 [AGENTS.md](../AGENTS.md) 为准，ClashModern 术语以 [GLOSSARY.md](../GLOSSARY.md) 为准；2026-12-23 及更早的阶段记录已归档至 [docs/archive/](archive/)。

**2027-01-02 三轨审计收口：** 以 [docs/test/goal-audit-closeout-20270102.md](test/goal-audit-closeout-20270102.md) 为交付边界（审计台账 + `verify-build-tool.ps1` / 产品单测门；**不**宣称安装包/TUN/服务模式全量 E2E）。图标 **P-01**：仅清单对比，默认不把 CFW 专有图标打入安装包。工具链：优先仓库内 `.build-tool/` 与产品 `.build/`，MSVC/Android 可按 [`.build-tool/manifests/TOOLCHAIN-POLICY.md`](../.build-tool/manifests/TOOLCHAIN-POLICY.md) 延迟迁移；CI runner SDK 与本地路径分离。

## 1. 当前架构

仓库由三个独立产品和一组独立的订阅转换组件组成，不能当作单一 npm / Flutter / Cargo 工程处理。

| 组件 | 路径 | 当前形态 | 产物位置 |
| --- | --- | --- | --- |
| ClashElectron | `ClashElectron/` | 原生 Vue 3 + TypeScript + Vite 前端（`ClashElectron/app/`，含 CodeMirror 6、Pinia、Vue Router）+ 纯 Rust Windows SCM 服务宿主（`ClashElectron/service/`，`MihomoService.exe`），支持 Classic 与 MIUIX 两版。上游 `0.20.21` 补丁流程已退役。 | `dist/ClashElectron/` |
| ClashNative | `ClashNative/` | Flutter 桌面 UI（`desktop/`）+ Go stdio bridge（`bridge/`，含 Sentry）+ Rust 系统助手（`system/`，`cfw-system`）。目标平台为 Windows 与 Linux。行为说明见 [ClashNative/README.md](../ClashNative/README.md)。 | `dist/ClashNative/` |
| ClashModern | `ClashModern/` | Flutter UI（`app/`）+ 合并后的 Rust `cdylib`（`core/`，经 `dart:ffi` 调用，无 Go bridge 进程）+ Rust SCM 宿主（`core-service/`）+ Go JNI Android 内核（`android-core/`）。目标平台为 Windows x64、Linux amd64 与 Android（`arm64-v8a`、`armeabi-v7a`、`x86_64`）。不含 Sentry 以控制内存预算。架构与状态见 [ClashModern/PLAN.md](../ClashModern/PLAN.md)、[ClashModern/audit-report.md](../ClashModern/audit-report.md)、[ClashModern/dist/MEM_BENCH_REPORT.md](../ClashModern/dist/MEM_BENCH_REPORT.md)。 | `dist/ClashModern/` |
| Subconverter / sub-web | `subconverter/`、`sub-web/` | 共享本地 `MetaCubeX/subconverter v0.9.2` 配置与适配后的 Vue 前端（构建后复制到 `subconverter/web/`）。独立打包，禁止打入任何客户端安装包。仅从 `CFW_SUBCONVERTER_DIR`、`<resources>/subconverter`、`<exe>/subconverter`、`<exe>/../subconverter`、`%ProgramFiles%\CFW Subconverter`、`/opt/cfw-subconverter` 自动发现（已移除用户可写路径）。 | `dist/Subconverter/` |

跨产品统一约束：

- 字体统一使用 `MiSans`（`MiSansVF.ttf`，可变字重）作为主字体、`TwemojiMozilla` 作为 emoji 回退。
- 共享订阅目录：Electron 的 `clashPath` 为 `~/.config/clash`；ClashNative 与 ClashModern 首启默认将 `<home>/profiles` 链接（Unix symlink / Windows NTFS junction）到旧版 CFW 目录，并配合乐观并发写入（digest 对比 + 三方合并）。
- ClashModern 的 Engine Protocol 约定见 [ADR 0001](adr/0001-engine-protocol-pinned-by-fixture-not-codegen.md)。

## 2. 版本基线

各版本号语义不同，不要强行合并：

| 维度 | 当前值 | 来源 |
| --- | --- | --- |
| 用户可见发行版 | `2027.01.001` | 根目录 [VERSION](../VERSION) |
| Cargo / Dart / Electron App SemVer | `2027.1.1`（`package.json` / `Cargo.toml` / `pubspec.yaml` 以各自文件为准） | `ClashElectron/app/package.json`、`ClashElectron/service/Cargo.toml`、`ClashModern/Cargo.toml`、`ClashModern/app/pubspec.yaml`、`ClashNative/desktop/pubspec.yaml` |
| Flutter Android SemVer | `2027.1.1+1` | `ClashModern/app/pubspec.yaml` |
| `cfw-system` crate 版本 | `0.20.6` | `ClashNative/system/Cargo.toml` |
| 内部 `VersionCode` | 打包时刻 `yyyymmdd-hhmmss` | `ClashElectron/version.ps1` 与各打包脚本注入 `/DVersionCode=` |
| Windows PE `VersionInfoVersion` | `2027.1.1.0` | `ConvertTo-CfwPeVersion`（`ClashElectron/version.ps1`） |
| Android `versionCode` | `yyyyMMdd*100+n`（`n=0..99`） | `ClashModern/tools/build-android.ps1` |
| 上游 CFW 参考格式 | `0.20.21` | `AGENTS.md` |
| 固定核心与工具链 | Mihomo `1.19.36`、Electron `45.8.3`、Go `1.27.5`、Rust `1.101.0`、Flutter `3.50.4`、NDK `30.0.16248370`、Gradle `9.9.4`、JDK `25`、Inno Setup `7.1.1`、subconverter `v0.9.2`、TypeScript `6.0.3`、`@types/node` `26.6.12` | `AGENTS.md`、`ClashElectron/prepare.ps1`、`ClashElectron/fetch-subconverter.ps1`、`ClashModern/android-core/go.mod`、`ClashModern/android-core/core_engine.go` |
| ClashModern FFI C-ABI | `CM_ABI_VERSION = 1`（`cm_engine_abi_version()`） | `ClashModern/core/src/ffi.rs` |

`ClashElectron/app/package-lock.json` 顶部 `"version"` 现为 `2027.1.1`，与 `package.json` 一致（旧文档中的 `2026.12.0` 偏差已不存在）。

## 3. 2026-12-23 以来关键里程碑

以下提交按主题归纳自当前 `git log`：

| 提交 | 日期 | 变更要点 |
| --- | --- | --- |
| `5c33601` | 2026-12-27 | ClashElectron 瘦身 ASAR/字体（MiSans WOFF2、去重 Twemoji），用纯 Rust `ClashElectron/service`（`MihomoService.exe`）替换 WinSW，并在 Inno `ssPostInstall` 触发非阻塞 NTFS LZX 压缩（`compact.exe /exe:lzx`）。 |
| `27275b3`、`c633ed9`、`a426056`、`d9dfed4`、`9d5a3c5` | 2026-12-27 | 增加 ClashElectron Windows ARM64 支持与静态 CRT、便携版内置 MSVC CRT DLL、整合 CI 签名 job 并压平发布产物、降低安装器与云端构建开销。 |
| `4633a97` | 2026-12-30 | 用 SHA-256 重签遗留 SHA-1 PE 文件，并签名完整 ClashModern 便携包。 |
| `19b710c` | 2027-01-01 | 修复 Windows LocalSystem 服务账户处理、MIUIX 弹窗间距、剪贴板回归与安装器发行版号传递。 |
| `b2c591b`、`a95e4a8` | 2027-01-01 | 将 `Country.mmdb` 随仓库提供并切换为优先使用聚合的 MetaCubeX `Country.mmdb`（提升中国 IP 覆盖）。 |
| `779c2be` | 2027-01-01 | ClashElectron UI 原生重写为 Vue 3 + TypeScript + Vite（`ClashElectron/app/`），隔离用户 mixin/parser JS 到一次性子进程（`js-sandbox-runner.ts`），锁定并校验外部下载（mihomo、`Country.mmdb`、linuxdeploy、licenses）与 subconverter 归档，移除用户可写 subconverter 发现路径，补齐许可证文件并提升发行版至 `2027.01.001`。 |
| `acb8195` | 2027-01-01 | 审计修复：发行版 asar 查找、启动阻塞、路由懒加载 chunk，以及 ClashModern Android 发行签名处理。 |
| `3bb9a5e` | 2027-01-01 | 安全加固：CI/供应链（新增 `.github/dependabot.yml`、移除冗余 `sub-web/.github/workflows/`）、ClashNative Sentry 脱敏（`bridge/sentry.go`）、ClashModern arm64 核心更新（`core/src/coreupd.rs`），以及 `CM_ABI_VERSION` FFI ABI 版本导出。 |
| `9d34439` | 2027-01-01 | `chore(release): bump tree to 2027.01.003` |
| `1acfaed` | 2027-01-01 | Electron build tools lockfile 将 `glob` 覆盖为 `15.0.20` |
| `6c6106d` … `045f552` | 2027-01-01 | Modern 全宽设置、QA 隔离 E2E、Android VPN `allow-lan` 关闭、备份分享与权限生命周期、布局 insets；测试记录见 [docs/test/run-20270101.md](test/run-20270101.md) |
| `d275db6`、`0715db9` | 2027-01-02 | ClashElectron 修复：剔除失效与仅链路本地地址网卡绑定、补齐已有 `dns` 配置缺失的引导解析器（`proxy-server-nameserver`/`default-nameserver`）、修复托盘菜单异步竞态与 `&` 转义、统一附加 `profileTimes`、修正日志页暂停/启动按钮样式。 |
| `15f4676` | 2027-01-02 | `chore(release): set tree version to 2027.01.001`（推送签名 tag `v2027.01.001`，并升级适配 `ClashElectron/app` 的 `@types/node` 至 `26.6.12`、TypeScript 至 `6.0.3`；TS 7.1.2 暂受 `vue-tsc@3.4.5` 引用 `./lib/tsc` 限制）。 |

## 4. 隔离、签名与脚本不变量

- **严格隔离**：绝不停止、重启或修改现网 CFW 安装目录、`~/.config/clash` 或物理手机；测试与探测一律使用临时 home、`127.0.0.1:0` 动态端口以及独立 `--user-data-dir`。
- **PowerShell 兼容性**：随安装包发往终端用户的脚本必须兼容 Windows PowerShell 5.1（无 `#Requires -Version 7.0`、无 `-AsHashtable`、无 .NET Core 专用 API）；构建与测试脚本可使用 PowerShell 7。
- **签名策略**：证书选择、轮换、时间戳与校验集中在 `ClashElectron/sign-policy.ps1`；SimplySign 额度有限，不重签未变更二进制。Electron 与 Native 打包在签名缺失或无效时 fail closed，ClashModern 允许降级并告警（`-SkipSign` 强制未签名并传入 `/DSkipSign=1`）。
- **Android 发行签名**：使用 `ClashModern/app/android/key.properties` 与 `layerfield-release.keystore`（git 忽略，缺失时回退 debug）。
- **Inno 安装包**：统一使用 `Compression=lzma2/normal` + `SolidCompression=no`，且缺少 `/DVersionCode=` 时拒绝编译。
- **安全模型**：详见 [THREAT-MODEL.md](../THREAT-MODEL.md) 与 [SECURITY.md](../SECURITY.md)。

## 5. 文档索引

- 历史文档归档：[docs/archive/](archive/)（含旧版 `handover.md`、`test-report.md`、`code-review.md`、`dependency-upgrade-2026-12-23.md`、`startup-optimization.md`）
- 架构决策记录：[docs/adr/0001-engine-protocol-pinned-by-fixture-not-codegen.md](adr/0001-engine-protocol-pinned-by-fixture-not-codegen.md)
- 架构评审报告：[docs/architecture/2026-12-23-clashelectron-review.html](architecture/2026-12-23-clashelectron-review.html)
- 安装器界面截图与说明：[docs/installer/README.md](installer/README.md)
- 当轮验证状态：[docs/test-report.md](test-report.md)
