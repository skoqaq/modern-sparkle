# 开机冷启动优化（2026-12-23）

> **历史快照（2026-12-23）：** 本文记录早期基线 `e1ccd5f` 的冷启动优化测量，不代表 `2027.01.002` 最新性能数据。

## 改动范围

- **ClashModern 桌面端**：`_bootstrap` 立即开始创建窗口，同时启动 `AppState.initialize`，不再等窗口初始化完成后才打开内核。引擎打开、首屏数据和窗口创建并行；`hideAfterStartup` 在隐藏窗口前等待窗口创建完成，避免后台启动时操作尚不存在的窗口。首次 `preferences-schema`、`syncState`、`proxy-status` 并发发出。内部创建的 `AppState` 随应用组件销毁释放定时器。
- **Clash Native 桌面端**：`Bridge` 子进程启动和 `startsInTray` 读取提前到 `SentryFlutter.init` 之前，让 Go bridge 和 mihomo 的准备与 Sentry 初始化重叠；Sentry 初始化失败时停止 bridge，再抛出错误。窗口创建和首屏渲染顺序未改。
- **未改动**：服务模式启动前的停止/重启逻辑保持不变；`randomControllerPort` 每次启动会生成新的控制端口，直接附着已运行服务需要另行设计。未改 mihomo 参数、Electron 补丁锚点，也未重新签名或生成发布包。

## 验证

- ClashModern Flutter 全量测试 86 项通过，包含新增的 `startup_overlap_test.dart`：验证窗口创建与 `core.open` 确实重叠，以及 `hideAfterStartup` 等待窗口创建完成。
- ClashNative Flutter 测试 9 项通过，`flutter analyze --no-fatal-infos` 无问题。
- ClashModern `dart analyze` 无问题；Rust workspace 测试 147 项通过（含 143 项库单测、3 项集成测试和 1 项服务宿主测试）；Windows release 构建成功（未打包签名）。
- ClashNative bridge `go test ./...` 与 `go vet ./...` 通过。
- `git diff --check` 通过。

## 真实 A/B 结果

在临时隔离目录和空订阅模板下，用 HEAD `e1ccd5f` 的 Windows release 构建与优化构建交替运行，各 15 次。计时从创建进程开始，到读取该次 `runtime.yaml` 中的随机控制端口并成功建立 TCP 连接为止（即 mihomo 控制端口开始监听）：

| 指标（中位数） | 基线 | 优化后 | 变化 |
|---|---:|---:|---:|
| mihomo 控制端口就绪 | 1236.5 ms | 1063.5 ms | -173.0 ms（-14.0%） |
| 窗口首次可见 | 956.4 ms | 966.0 ms | 基本持平 |

该机器、空订阅样本和进程计时受系统调度波动影响，结果只说明控制端口就绪这一启动阶段的中位数改善，不等同于完整可交互首屏耗时。

## 验证边界

本轮未打包签名前不修改 `dist/`；真实安装后的开机自启、服务模式和管理员权限路径仍需在隔离安装环境实测。
