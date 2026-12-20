# 代码审查报告

本文档记录 2026-12-20 对整个仓库的三轮代码审查结果。三轮流程：第一轮按产品分区并行深审（问题与可读性），第二轮独立验证复核与安全横切扫描，第三轮终审裁决。工作区未提交的修改（ClashModern Android 相关 8 个文件 + 2 个新测试文件）已纳入审查。

审查为只读：未修改任何源文件。结论与 [TEST_REPORT.md](TEST_REPORT.md) 的已知跟进项做了去重。

## 方法

| 轮次 | 内容 | 覆盖 |
| --- | --- | --- |
| 第一轮 | 4 个并行分区审查：Electron + 共享脚本；Native（Go/Rust/Dart）；ClashModern（Rust/Go）；ClashModern（Dart/Kotlin） | 全树约 45k 行 |
| 第二轮 | 2 个并行验证组复核 15 条重点发现；1 个安全组扫描 secret 泄漏、TLS、路径穿越 | 重点发现 + 横切维度 |
| 第三轮 | 终审：裁决验证分歧、定稿严重度、汇总 | 全部发现 |

验证组共复核 15 条：11 条确认（含 5 条修正细节），0 条完全驳回。下文每条标注验证状态：`[已复核]` 表示经第二轮独立验证，`[第一轮]` 表示仅有第一轮证据（证据链完整，未发现矛盾）。

## 摘要

| 严重度 | 数量 | 说明 |
| --- | --- | --- |
| Major | 5 | 功能失效或崩溃风险，建议尽快修复 |
| Minor | 24 | 真实缺陷，影响可控 |
| 信息级 | 2 | 记录在案，暂不处理 |

已知跟进项关联：TEST_REPORT.md 的跟进项 1（Android 冷启动 traffic-totals 横幅）已被工作区未提交代码修复并经本轮确认；跟进项 2（subconverter.cjs 相对路径）与 3（Native 防火墙检查）保持原状，本文不重复展开。

## 已确认问题

### Major

#### M1. Go `StartCore` 无控制器就绪探测，绑定失败静默死亡 `[已复核]`

- 位置：`ClashModern/android_core/core_engine.go:150-203`
- `hub.ApplyConfig` → `route.ReCreateServer` 是异步的（mihomo 源码 `hub/route/server.go:92-93` 为 `go start(cfg)`）；绑定失败只写日志（`server.go:173-177`），错误不上抛，`StartCore` 无条件返回 `nil` 并置 `coreRunning=true`。对比桌面路径 `engine.rs:369-394` 有 10 秒 `/version` 轮询。
- 影响：Android 上若 Kotlin 分配的端口绑定失败（`allocateFreeLoopbackPort` 存在绑定后立即释放的 TOCTOU 窗口，量级毫秒级，概率低），VPN 隧道正常但控制面（切节点、日志、流量统计）静默断连，UI 却显示 Connected，唯一线索在 logcat。
- 修复方向：`ApplyConfig` 后轮询 `http://{endpoint}/version`（如 5s × 50ms），超时返回 error，与 Rust 侧 `android_vpn_state` 的 rebind 流程衔接。

#### M2. 前台通知提升过晚，`.so` 加载失败时触发系统强杀 `[已复核]`

- 位置：`ClashModern/app/android/.../ClashVpnService.kt:220`（首个 `startForeground`）；调用方 `MainActivity.kt:200-219`
- `startForegroundService` 之后，首个 `promoteForegroundNotification` 排在 `!nativeLoaded`（187-189 行）等多个可抛异常步骤之后。这些路径上服务从未进入 foreground，Android 12+ 约 5 秒后抛 `ForegroundServiceDidNotStartInTimeException` 杀掉整个进程，连 Dart 侧已弹出的错误提示一起消失。空 yaml 路径经验证基本不可达（`android-render-runtime` 恒返回非空 yaml），现实触发点是 `libclash.so` 加载失败（ABI 不匹配或安装损坏），概率低但真实。
- 修复方向：`onCreate`/`onStartCommand` 立即提升一个中性前台通知，失败路径改为先 promote 再报错。

#### M3. PAC + 服务模式下 Quit 静默失败，错误永无反馈 `[已复核]`

- 位置：`Native/desktop/lib/preferences.dart:858-863`（`closeNormally`）、`preferences.dart:133` 与 `main.dart:294`（两处裸调用）、`Native/bridge/main.go:286-288`（PAC 拒绝分支）
- 轻量模式 + 服务模式 + PAC 系统代理可以合法共存（`preferences.go:212-215` 不挡 PAC）。此组合下 `serviceHealthy` 为 true，`closeNormally` 走 `detach-service`，Go 端按设计拒绝（桥进程退出会 `stopPAC()`），但 Dart 侧 `await` 抛错无人处理：无 snackbar、无对话框，退出流程直接中断。用户点 Quit 毫无反应，只能从任务管理器杀进程。
- 附带：`main.go:428-429` 关闭服务模式不清 `lightweightMode`，设置层留下不一致状态（因 `serviceHealthy` 门控，当前不触发退出失效，但属于潜伏脏状态）。
- 修复方向：`closeNormally` 捕获 detach 错误并降级为普通退出或给出提示；`service-mode` 关闭时同步复位 `lightweightMode`。

#### M4. Android 上 renew-secret 后 Rust 轮询 401，UI 断连 `[已复核，因果链修正]`

- 位置：`ClashModern/core/src/dispatch.rs:665-689`（`renew_secret`）、`ClashVpnService.kt:214-218`（随机 UUID 为常态：Dart `startVpn` 不传 secret）、`core_engine.go:127-129`（运行中 Go core 持有注入的 UUID）
- 修正后的机制（第一轮描述的"settings 不同步"不成立，`renew_secret` 实际两处都写）：Android 上 `renew-secret` 只更新 Rust 侧 `engine.core.secret` 并重写 runtime.yaml，但运行中的 JNI core 仍持有启动时注入的 UUID secret，且 renew 后没有任何 `android-vpn-state` 回推（全部调用点仅 `app_state.dart:335/682/711`）。此后 Rust 每秒轮询 401，`poll` catch 置 `connected:false`，UI 显示断连。应用 pause→resume 时 `_rebindAndroidVpn` 用快照旧 UUID 回推可自愈，无需重启 VPN。
- 修复方向：`renew-secret` 在 android 模式拒绝并提示重启 VPN，或 renew 后由 Dart 触发 `android-vpn-state` 同步 + VPN 重载。

#### M5. 内核错误原文直达用户界面 `[已复核]`

- 位置：`ClashModern/app/lib/src/core/app_state.dart:590-594`（poll catch 写 `e.toString()`）、`app_state.dart:637-638`（`operate` toast）、`main.dart:308-322`（`_ErrorBanner` 无文案映射层）
- `CoreRpcException.toString()` 拼出 `method: message`（`core_client.dart:10`），FFI error 路径则经 `core_ffi.dart:433` 变成 `StateError`（`Bad state: http://127.0.0.1:35987/connections: ...` 即实测截图文案，与 TEST_REPORT.md 记录吻合；运行中 401 则显示 `Mihomo HTTP 401: Unauthorized` 格式）。两条路径都把实现细节直接呈现给用户，且 poll 失败时横幅每秒刷新。
- 工作区未提交代码已修复冷启动主场景（poll 的 `!connected` 门控 + Android 横幅的 `vpnActive` 门控，`android_adaptive_test.dart:116-131` 有回归测试），本条是残余面：`connected` 为 true 但请求失败时仍裸奔。
- 修复方向：在 banner/toast 边界把 `CoreRpcException` 映射为本地化文案（"内核未响应"等），原始串留日志或调试页。

### Minor

脚本与构建：

| # | 位置 | 问题 | 修复方向 | 状态 |
| --- | --- | --- | --- | --- |
| m1 | `src/maintenance.ps1:34-35` | `WaitOne(0)` 遇 abandoned mutex 抛裸 `AbandonedMutexException`，发生在 try 之外，无 last-error.txt；named mutex 随句柄销毁自愈，故为一次性失败，但错误信息误导且无记录 | 获取移进 try 或 catch abandoned 异常视为已获取 | `[已复核]`（由 major 降级） |
| m2 | `src/maintenance.ps1:67` + `src/runtime.cjs:79-81` | 成功路径不删 `last-error.txt`，UAC 取消/超时后展示上一次失败的陈旧消息 | 入口先删旧文件，或校验 mtime | `[第一轮]` |
| m3 | `src/general-windows.ps1:107`、`ClashModern/tools/general-windows.ps1:127` | `Start-Process -ArgumentList` 数组不加引号，含空格的用户目录（`C:\Users\John Smith`）使 wt.exe 解析错位；同脚本 40 行对 `-File` 已手工加引号 | `'-d', ('"{0}"' -f $work)` | `[已复核]` |
| m4 | `src/patch.py:267-272` | localize 的 `json.loads` 遇 JS 特有转义（`\xNN`）抛未捕获异常，patch 以晦涩 traceback 失败 | try 包裹，不可解析则跳过 | `[第一轮]` |
| m5 | `src/patch.py:98,224,238-245,257-261,330-332` | 多处内部 `str.replace` 无 once 断言，prettier 输出漂移时静默 no-op，产出运行时才暴露的坏包，与 once() 安全网声明不一致 | 封装带断言的 `replace_once` 辅助 | `[第一轮]` |
| m6 | `src/patch.py:20,263,366,387,393` | `read_text()/write_text()` 未显式 `encoding="utf-8"`，`LANG=C` 环境处理 `zh-CN.json` 直接崩 | 全部显式 utf-8 | `[第一轮]` |
| m7 | `src/patch.py:402-406` | 硬编码开发者私人字体路径作回退，缺失时报无解释的 `FileNotFoundError` | 改 `CFW_FONT_PATH` 环境变量 + 明确报错 | `[第一轮]` |
| m8 | `src/prepare.sh:49,50,56` | 三个尾部下载缺 `--retry 3`（主下载都有），瞬时抖动报废整次构建 | 统一加 `--retry 3` | `[第一轮]` |
| m9 | `src/sign-policy.ps1:174` | PS 5.1 下原生命令 stderr 重定向 + EAP=Stop 会把探测失败变成终止错误，破坏 python helper 回退机制；当前标构建专用（PS7）故潜伏 | 探测处临时 `EAP='Continue'` | `[第一轮]` |
| m10 | `Native/tools/service.ps1:60` vs `ClashModern/tools/service.ps1:82` | 两份复制件 `service-remove` 语义已分叉：Native 版失败即抛，ClashModern 版静默继续 `sc delete`，可能删除仍在运行的服务 | 统一回 Native 版语义，复制件标注 canonical 副本 | `[第一轮]` |
| m11 | `ClashModern/android_core/core_engine.go:25,149,66-72` + 测试 | `DefaultMihomoVersion = "v1.19.34"` 与 go.mod/ldflag 的 v1.19.35 漂移，ldflag 缺失时 fallback 报错误版本（与 m12 同源） | 三处一起升至 v1.19.35 | `[第一轮]` |
| m12 | `ClashModern/tools/build-android.ps1:110` | mihomo 版本在 ldflag 与 go.mod 双写，升级易漏改 | 从 go.mod 解析或加交叉引用注释 | `[第一轮]` |

Native（Go / Rust / Dart）：

| # | 位置 | 问题 | 修复方向 | 状态 |
| --- | --- | --- | --- | --- |
| m13 | `Native/bridge/scripts.go:57-93` | Goja 沙箱 loopback 拦截只查初始 URL：重定向每跳不复检（`http.DefaultClient` 默认跟随 10 跳）、域名解析到 127.0.0.1 不拦；恶意 parser 脚本可借此读内网/本机服务。需用户主动安装恶意脚本，低危；但注释声明的 "loopback requests are blocked" 不变量可被击穿 | `CheckRedirect` 每跳复检 + `Dialer.Control` 校验解析 IP | `[已复核，安全组独立发现]` |
| m14 | `Native/desktop/lib/bridge.dart:69` | stdout 的 `jsonDecode` 抛错时成 zone 未捕获错误，不触发 `_fail` 清理挂起请求 | decode 包 try/catch 出错走 `_fail` | `[第一轮]` |
| m15 | `Native/desktop/lib/bridge.dart:129-145` | `stop()` 关 stdin 后无限等 exitCode，无超时无 kill 兜底；手动添加/更新订阅（阻塞主循环 40-75s）期间退出，托盘与进程滞留（窗口已 hide，不冻结） | stop 加超时，超时 `Process.kill` | `[已复核]` |
| m16 | `Native/desktop/lib/main.dart:909` | 桥进程崩溃后若 `state` 非空，boot 错误页 Retry 不可达，无任何重连入口，只能重启应用 | 崩溃后提供显式重连动作 | `[第一轮]` |
| m17 | `Native/bridge/operations.go:282,295` | `importFolder` 失败回滚中恢复 apply 的返回值被丢弃，二次失败导致磁盘与内存状态分裂且无日志 | 记录或并入 joined error | `[第一轮]` |
| m18 | `Native/system/src/main.rs:335-343` | `change_proxy` 恢复失败时恢复错误顶替原始错误返回，备份停留中间态 | 拼接两个错误一起返回 | `[第一轮]` |
| m19 | `Native/desktop/lib/main.dart:1197-1207` | 内置文本编辑器与 `profile-diff` save 不带 revision，外部编辑器并发时后保存者静默覆盖；与 AGENTS.md "editor save 必须带 revision" 声明不一致（与原版 CFW 行为一致） | 补 revision 参数或修正文档口径 | `[第一轮]` |
| m20 | `Native/desktop/lib/main.dart:90-94` | `dispose()` 与排队中的 tray 绘制存在竞态，可对已 dispose 的 `ui.Image` 再使用，退出瞬间未处理异常 | await 点检查 `exiting` 后再触碰 | `[第一轮]` |

ClashModern（Rust / Go / Dart / Kotlin）：

| # | 位置 | 问题 | 修复方向 | 状态 |
| --- | --- | --- | --- | --- |
| m21 | `ClashModern/core/src/engine.rs:701-709` | android 早退分支先写 runtime.yaml 再 `save_catalog()?`，后者失败无回滚（桌面路径有 `core.restore` 等价物）；另：跳过 `restore_choices` 的正确性依赖 mihomo `profile.store-selected` 默认值，建议注释防"补齐" | 调整顺序或加注释 | `[第一轮]` |
| m22 | `ClashModern/core/src/ffi.rs:168-171` | 畸形 args JSON 静默降级为空参执行；仓内调用方均 `jsonEncode` 故不可达，属健壮性缺口（破坏性方法多有前置校验兜住） | 返回 `{"error": "invalid args JSON"}` | `[已复核]` |
| m23 | `ClashModern/core/Cargo.toml:18` × `ffi.rs:15-18` | `panic = "abort"` 使 catch_unwind 兜底仅 debug 生效，文档给人虚假安全感；主要 panic 面已归纳验证安全，boa 为第三方解释器残余风险不为零 | 文档注明 release 语义，脚本引擎边界单独兜底 | `[第一轮]` |
| m24 | `ClashModern/app/.../MainActivity.kt:135-180` | `getVpnState` 主线程同步取 `stateLock`，worker 线程持锁贯穿 `establish()` + `nativeStart()`（秒级）；触发需 resume 恰撞持锁窗口，低概率 jank/ANR | `getVpnState` 走 worker 或改 tryLock | `[已复核]`（由 major 降级） |
| m25 | `ClashModern/app/.../MainActivity.kt:90-105,123-133` | `onDestroy` 不清理 `pendingServiceRunnables`，排队的 `Result` 永不完成；`worker.shutdown()` 后排队任务抛 `RejectedExecutionException` | 排空队列并回 error | `[第一轮]` |
| m26 | `ClashModern/app/lib/src/core/app_state.dart:520-527` | 新门控分支 `syncState()`（内含 notify）后又显式 notify，断开态每秒双通知；托盘速度图标不重绘 | 去掉第二次 notify，补托盘刷新 | `[第一轮]` |
| m27 | `ClashModern/app/lib/src/core/app_state.dart:359` | resume 路径 `unawaited(_rebindAndroidVpn().then((_) => syncState()))`，syncState 无 catch，引擎恰关时未处理异步异常 | 包 catchError | `[第一轮]` |
| m28 | `ClashModern/app/lib/src/views/proxies_view.dart:1016-1019` × `829` | 返回按钮用 `MediaQuery` 判定、布局用 `LayoutBuilder` 约束判定，不一致带真实存在。Android 上实际症状（已修正方向）：竖屏判定 + 横屏布局时出现死按钮，且系统返回键经 PopScope 直接退后台；桌面近方形窗口被 rail 压缩时全屏节点面板无返回键 | 统一以 `box` 约束判定 | `[已复核]` |

### 信息级

| # | 位置 | 说明 |
| --- | --- | --- |
| i1 | `Native/bridge/profiles.go:323-325`、`ClashModern/core/src/fetch.rs:323` | 订阅 fetch 的 `url.Error` 原文内嵌完整 URL（含 token），仅 UI 瞬态展示；已验证三侧（writeLog/RingLog/Electron console）均不落盘。未来若把 dispatch 错误写日志，需先脱敏 query |
| i2 | `ClashModern/core/src/engine.rs:902-920`（新增测试） | `shutdown_signal()` 后未 drop engine 即 `remove_dir_all`，Windows 上残留临时目录被 `let _ =` 吞掉；drop 后再删 |
| i3 | `ClashModern/android_core/clash_android.go:18-24` | `CmClashStart` 指针无判空（`C.GoString(nil)` 段错误），free 契约无注释；仓内无调用方，属外部探测 ABI |
| i4 | `ClashModern/core/src/dispatch.rs:242-247` | android 模式 `"restart"` 退化为仅重写 runtime.yaml，语义变化未在 `android.rs` 文档声明 |

## 第二轮调整记录

验证组共复核 15 条，5 条修正、0 条驳回：

| 原发现 | 原判 | 终判 | 修正内容 |
| --- | --- | --- | --- |
| Mutex 卡死 | major | m1（minor） | named mutex 随最后句柄关闭销毁，失败一次性自愈，非"持续到重启" |
| Native 退出失效 | major | M3（major） | "轻量后关服务→退出失效"被 `serviceHealthy` 门控否决；真实持久路径是 PAC 组合静默拒绝 |
| coreSecret 双真相源 | major | M4（major） | `renew_secret` 实际两处都写；真实缺口是 renew 后无回推 + resume 自愈 |
| 主线程锁阻塞 | major | m24（minor） | 调用面核实后触发窗口远窄于描述 |
| 裸异常文案 | major | M5（major） | 机制成立；实测 `Bad state:` 文案经核实来自 FFI error→`StateError` 路径（第一轮链路分析正确），运行中 401 走 `CoreRpcException` 格式，两条路径并存 |
| 平板返回按钮 | minor | m28 | 失效方向修正：Android 上是死按钮 + 系统返回退后台，"返回键消失"只在桌面近方形窗口成立 |

## 可读性评估

总体结论：四个区域的代码质量都高于同类项目平均水准，风格纪律性强（格式化与 lint 门控全绿），命名清晰、注释普遍解释"为什么"而非"是什么"。可维护性压力集中在三处：UI 大文件、复制式分发的 shipped 脚本、以及错误处理哲学在 UI 边界的不一致。

**Native bridge（Go）**：结构最清晰的一片。单一 RPC 循环 + channel 边界 + `fileChange/commitChanges/restoreChanges` 事务原语贯穿全部写路径，审计成本低。短板：`main.go` 的 dispatch 约 390 行 switch 同时承担路由、编排和用户可见文案（如 commitProfile 硬编码中文通知，与"桥端不负责文案"取向不符）；`loadIndex` 回滚阶梯与 `importFolder` 目录交换逻辑密度过高，正确性依赖语句顺序，值得拆小函数。

**Native desktop（Dart）**：part 文件按页面切分职责清楚，`mounted`/dispose 纪律一致。`main.dart`（1615 行）在 app shell 之外塞了整个 Profiles 页，建议再拆一个 part；`proxies()`/`logPage` 深层嵌套构建器和每秒全量 `parseLog`（最多 5000 行）在可读性与性能上都有优化空间。

**ClashModern core（Rust）**：dispatch.rs 的 2288 行单 match 是对 Go bridge 的忠实移植，section banner 注释导航清晰，方法名与 Native 逐一对齐，回滚模式高度统一，是纪律性最好的巨型分发器之一；`android.rs` 模块文档带 PLAN 引用。扣分点：`urlencode` 与 `url_path_escape` 逐字节重复（dispatch.rs:340-350 × engine.rs:484-494，且已互相 use），`read_runtime`/`read_optional` 同型重复，各删一份。

**ClashModern app（Dart）**：状态收敛在单一 `AppState`（getter 明确），view 只消费状态，i18n 统一，mock/harness 测试基建质量高。本次新增的平板分支让 `proxies_view.dart`（1280 行，`_buildTablet` 约 400 行闭包拼装，空状态与手机分支逐字重复）和 `main.dart`（三份重复的错误横幅/toast 组装、`labels` 与 `_DesktopRail._navItems` 平行数组耦合）越过合理单文件规模；`selectProfile` 是第 4 处 "`call('proxies')` → `_groups`" 复制粘贴，应抽 `_reloadGroups()`。建议抽 `_TabletProxiesPage` StatefulWidget 与共享的横幅/空状态组件。

**Electron src/ 与 PowerShell**：错误处理普遍 fail-loud，注入面系统性封死，5.1 约束文件头声明且经得起字节级检查。主要负担：patch.py 锚点手术的 `once()` 与无断言 `replace` 混用，安全网覆盖不全；三组 shipped 复制件（service.ps1、general-windows.ps1、signtool 查找）已出现行为漂移且无机器可查的同步机制，建议加一致性检查脚本或文件头标注 canonical 副本。

## 安全横切验证结论

三个维度整体干净，核心攻击面三产品栈对齐：

- **TLS**：全仓仅三处验证关闭点，为同一机制的三个实现，均显式 opt-in、整串 URL 精确匹配、仅作用于订阅抓取（`subscription-fetch.cjs:142,162`、`scripts.go:195-237`、`fetch.rs:31-82`）。核心更新与 GeoIP 下载走默认 verified client。Dart 两应用零 `badCertificateCallback`，Electron 无证书事件处理。
- **Secret**：生成、存储、轮换规范，REST 只走 Bearer 头，回传 UI 前显式删除；Sentry DSN 默认空且不含订阅 URL，ClashModern 按设计无遥测。dashboard URL 的 secret 在 fragment 中（继承上游设计，仅记录）。
- **路径**：profile 文件名两侧全量校验（`validFilename` / Rust 等价物带单测），新 id 均进程内生成；import/link-folder 先校验后交换带回滚；Electron IPC 仅两个 handler 且校验 sender frame；三侧 subconverter 临时目录唯一名 + 回环绑定 + 0600。

## 本轮修复与暂缓记录（2026-12-20）

### 已修复（Windows / Linux 桌面）

| 项 | 改动 |
| --- | --- |
| M3 | `Native/desktop/lib/preferences.dart`：`closeNormally` 捕获 detach 拒绝并提示后继续退出（桥退出路径会 `proxy-off` + `stopPAC`，清理安全）；`Native/bridge/main.go`：`service-mode` 关闭时同步复位 `lightweightMode`，回滚路径同步恢复 |
| M5 | `ClashModern/app/lib/src/core/app_state.dart`：新增 `_friendlyError`，`CoreRpcException` 在横幅与 toast 边界映射为本地化"内核未响应。"，其余错误（订阅、校验类）保留原文 |
| m26 | 同文件：`!connected` 门控分支去掉 `syncState()` 后的重复 `notifyListeners()`，改为与主路径一致的托盘速度图标刷新条件 |
| m27 | 同文件：resume 路径 `_rebindAndroidVpn().then(syncState)` 补 `catchError`，消除引擎关闭瞬间的未处理异步异常 |
| m3 | `src/general-windows.ps1:107`、`ClashModern/tools/general-windows.ps1:127`：wt.exe `-d` 参数显式引号包裹，含空格用户目录不再解析错位 |
| m10 | `ClashModern/tools/service.ps1`：`service-remove` 的 `Stop-Service` 去掉 `-ErrorAction SilentlyContinue`，与 Native 版失败即抛语义对齐 |

### Android 暂缓清单（记录在案，待后续轮次处理）

1. M1：`android_core` `StartCore` 增加控制器 `/version` 就绪探测（建议 5s × 50ms），绑定失败上抛。
2. M2：`ClashVpnService` 在 `onCreate`/`onStartCommand` 立即提升中性前台通知，失败路径先 promote 再报错。
3. M4：`renew-secret` 在 android 模式拒绝并提示重启 VPN，或 renew 后触发 `android-vpn-state` 同步 + VPN 重载。
4. m11/m12：`android_core` 版本常量（`DefaultMihomoVersion`、注释、测试断言）从 v1.19.34 升至 v1.19.35，并与 `build-android.ps1` ldflag 建立单一来源。
5. m24：`getVpnState` 移出主线程同步锁路径（走 worker 或 `tryLock`）。
6. m25：`onDestroy` 排空 `pendingServiceRunnables` 并回复 error，防 `RejectedExecutionException`。
7. i2/i3/i4：新增测试的 `remove_dir_all` 时序、`CmClashStart` 判空、android 模式 `restart` 语义文档。

### 桌面暂缓（低优先级，保持记录状态）

m13（Goja 沙箱重定向/DNS 复检，低危）、m1/m2/m4-m9/m14-m20/m21-m23/m28 及信息级各项维持本报告描述，建议随下一次相关功能迭代顺带处理。

## 建议修复优先级

1. M1（Go 就绪探测）与 M4（Android renew-secret 断连）：Android 控制面的两个静默失效，同一次修复浪潮可覆盖。
2. M3（PAC Quit 静默失败）：用户可见的功能失效，修复成本低（加 catch + 提示）。
3. M2（前台通知提前）：在下次 Android 构建时顺带处理。
4. M5（错误文案映射）：与 m26/m27 一起在 app_state 做一次错误处理小重构。
5. m3/m10/m11（脚本空格路径、service-remove 分叉、版本漂移）：一次性脚本维护可全部清掉。
6. 可读性重构（proxies_view 拆分、错误横幅去重、urlencode 去重）：非紧急，建议在下个功能迭代顺带。
