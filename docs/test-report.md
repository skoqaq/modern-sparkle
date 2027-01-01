# 测试与验证报告（2027.01.003）

更新日期：`2027-01-01`（文档刷新：发行版号与 SemVer 文件同步至 `2027.01.003` / `2027.1.3`）。实机与套件结果以 [docs/test/run-20270101.md](test/run-20270101.md) 为准，本文件不编造未跑的编译结论。

本报告严格区分**本轮实际执行的只读核验**与**归档历史运行记录**。本轮未执行任何编译、单元测试、E2E 或实机/模拟器启动测试，也未触碰现网 CFW、`~/.config/clash` 或物理手机。

**2027-01-02 分支审计（图标/代理链/时间解析）**：单元测试结果、问题总表与修复台账见 [docs/test/goal-audit-20270102.md](test/goal-audit-20270102.md)；**正式收口说明**见 [docs/test/goal-audit-closeout-20270102.md](test/goal-audit-closeout-20270102.md)（交付 = 审计报告 + 测试门，**非**三轨全量 E2E verified）。图标 SHA 清单见 [docs/test/icon-inventory-20270102.json](test/icon-inventory-20270102.json)。Electron 隔离探针见 `tools/probe-electron-cdp.ps1`。仍不构成 `test-report.md` 全量 E2E 通过证明。

## 1. 本轮已核验项（只读检查）

| 检查项 | 结果 | 证据来源 |
| --- | --- | --- |
| 发行版号文件 | `2027.01.003` | [VERSION](../VERSION) |
| Dart / Electron / Rust 版本号 | `2027.1.3`（Flutter Android `2027.1.3+3`；`cfw-system` 为 `0.20.6`） | `ClashElectron/app/package.json`、`ClashElectron/service/Cargo.toml`、`ClashModern/Cargo.toml`、`ClashModern/app/pubspec.yaml`、`ClashNative/desktop/pubspec.yaml`、`ClashNative/system/Cargo.toml` |
| `ClashElectron/app/package-lock.json` 头部版本 | `2027.1.3`（与 `package.json` 一致） | `ClashElectron/app/package-lock.json` |
| 固定上游版本声明 | Mihomo `v1.19.36`、Electron `v45.8.3`、Go `1.27.5`、subconverter `v0.9.2`、NDK `30.0.16248370` | `ClashElectron/prepare.ps1`、`ClashElectron/fetch-subconverter.ps1`、`ClashModern/android-core/go.mod`、`ClashModern/android-core/core_engine.go`、`ClashModern/tools/build-android.ps1` |
| ClashModern FFI ABI 常量 | `CM_ABI_VERSION = 1`，导出 `cm_engine_abi_version()` | `ClashModern/core/src/ffi.rs` |
| 近期提交与工作区状态 | 核对最近 30 条 `git log`，确认 `5c33601`、`19b710c`、`a95e4a8`、`779c2be`、`acb8195`、`3bb9a5e` 内容 | `git log` / `git show --stat` |
| 关联文档与目录存在性 | `docs/archive/`、`docs/adr/`、`docs/architecture/`、`docs/installer/`、`ClashModern/PLAN.md`、`ClashModern/audit-report.md`、`ClashModern/dist/MEM_BENCH_REPORT.md`、`ClashNative/README.md`、`THREAT-MODEL.md`、`SECURITY.md`、`dist/` 均存在 | `Get-ChildItem` / `Test-Path` |

## 2. 本轮未重跑项（含归档历史记录参考）

下表中的历史结论摘自 [docs/archive/test-report.md](archive/test-report.md)（测试日期为 `2026-12-20`，早于目录重组、Vue 3 TS 重写、WinSW 替换为 Rust SCM 宿主、Mihomo 升至 `1.19.36` 与 `3bb9a5e` 安全加固）。**这些记录不能作为 `2027.01.001` 的通过证明，须在发布前重新执行。**

| 组件 | 归档记录（`2026-12-20`） | `2027.01.001` 本轮状态 |
| --- | --- | --- |
| ClashElectron（Classic / MIUIX） | 旧版补丁流程下 `patch.py` + `rolldown` + MIUIX CDP 探测通过 | 未重跑（已重写为 `ClashElectron/app/` Vue 3 TS + `ClashElectron/service/` Rust SCM） |
| ClashModern Windows | Rust `137` 项测试、Flutter `64/64`、Real-core E2E（当时为 `v1.19.34`）、启动冒烟通过 | 未重跑 |
| ClashModern Android | debug APK（当时 NDK `27.2.12479018`）、Go 单测、`emulator-5554` 启动通过（含 1 条停止态 `traffic-totals` 提示） | 未重跑 |
| ClashNative Windows | Go `vet/test`、Rust `3/3`、Flutter `9/9`、Real-core E2E、启动冒烟通过 | 未重跑 |
| 共享 PowerShell / subconverter | `general-windows.ps1` 解析与本地 subconverter E2E 通过 | 未重跑 |

## 3. 待执行的回归命令参考

发布或合入关键改动前，按受影响组件在隔离环境中执行（Windows 上 Python 命令前加 `PYTHONUTF8=1`）：

- **ClashElectron**：在 `ClashElectron/app/` 运行 `npm run typecheck`、`npm test`、`npm run build`；在 `ClashElectron/service/` 运行 `cargo test --locked`。
- **ClashModern**：在 `ClashModern/` 运行 `cargo test --workspace --locked` 与 `cargo clippy`；在 `ClashModern/app/` 运行 `flutter analyze` 与 `flutter test`；按需运行 `ClashModern/tests/e2e/core_flow.py`。
- **ClashNative**：在 `ClashNative/bridge/` 运行 `go vet ./...` 与 `go test ./...`；在 `ClashNative/system/` 运行 `cargo test --locked`；在 `ClashNative/desktop/` 运行 `flutter analyze` 与 `flutter test`。
- **sub-web**：在 `sub-web/` 运行 `npm run lint` 与 `npm run build`。
- **安全与隔离**：运行实机/CDP 探测时使用临时 `--home`、`--user-data-dir` 与动态 `127.0.0.1:0` 端口；未获授权时跳过生产签名（`-SkipSign`）。
