# 依赖升级与影响检查（2026-12-23）

> **历史快照（2026-12-23）：** 本文记录 2026-12-23 的依赖升级批次，后续已继续升级工具链并重写 `ClashElectron/app/`；当前固定版本以 [AGENTS.md](../../AGENTS.md) 与 [docs/handover.md](../handover.md) 为准。

## 已升级

### Flutter 桌面（ClashModern / ClashNative）

- `material_ui` 1.13.0 -> 1.14.0。
- `window_manager` 0.5.2 -> 0.7.2，`tray_manager` 0.5.3 -> 0.9.2。两者切换到 `nativeapi` / `nativeapi_flutter` 0.6.3，原 API 通过官方 `legacy.dart` 兼容入口保留。
- ClashNative 的 `sentry` / `sentry_flutter` 10.7.0 -> 10.9.0。
- 锁文件内可升级的传递依赖同步更新：`file_selector_android` 0.5.2+11 -> +13、`native_toolchain_c` 0.19.6 -> 0.19.7、`vector_math` 2.4.3 -> 2.4.4；Native 另含 `cupertino_ui` 1.1.8、`http` 1.7.0、`http_parser` 4.1.3、`jni` 1.3.0、`jni_util` 1.0.1、`uuid` 4.7.0。
- 新版桌面插件要求 Dart >=3.14 / Flutter >=3.50；两个应用的 `pubspec.yaml` 环境约束已更新，与仓库固定 Flutter 3.50.1 一致。
- `desktop_drop` 保持 0.8.4：0.9.x 要求 `cross_file` ^0.4，而当前 `file_selector` 锁定在需要 `cross_file` ^0.3 的版本，解析冲突。

影响：现有窗口和托盘调用需通过 `legacy.dart` 兼容层；`dart analyze` 分别出现 37、52 条 `deprecated_member_use` 提示，无编译错误。兼容层未来可能被移除，后续需要迁移到 nativeapi 新 API。

### Go bridge（ClashNative）

- `goja`、`starlark`、`sentry-go` 0.50.1、`regexp2` 2.16.0、`golang.org/x/sys` 0.51.0、`golang.org/x/text` 0.45.0、`pprof` 更新。
- `go test ./...` 和 `go vet ./...` 通过。

### Rust

- ClashNative `system/Cargo.lock`：`serde` / `serde_core` / `serde_derive` 1.0.229 -> 1.0.230；`cargo test --locked` 3 项通过。
- ClashModern Cargo 锁文件已在兼容范围内最新，无可升级项，未改动。

### Electron

- `package-lock.json` 在现有 semver 范围内更新，`package.json` 未改。包含 Babel 7.29.20/21、`@vue/reactivity` 与 `@vue/shared` 3.5.48、`accepts` 1.3.9、`axios` 1.23.0、`form-data` 4.0.7、`koa-compose` 4.3.1、`negotiator` 0.6.5、`postcss` 8.5.35、`re2js` 2.12.0、`ws` 8.23.4。
- `npm ci --omit=dev --ignore-scripts` 通过。
- Vue 2、`vue-router` 3、`vuex` 3、`marked` 4、`got` 9 等大版本升级需要重写前端与调用方，保留原版本；Vue 2 EOL 与 uuid 弃用提示仍在。

### sub-web

- `yarn upgrade` 在现有范围内更新：`axios` 1.23.0、`element-plus` 2.14.10、`vue` 3.5.48、`vue-router` 4.6.5、`vite` 8.4.5、`@vitejs/plugin-vue` 6.1.2、`sass` 1.109.0、Babel 7.29.20/21。
- ESLint 10、`eslint-plugin-vue` 10、Sass 2 属于破坏性大版本，暂不升级。
- `yarn build` 与 `yarn lint` 通过。

## 验证结果

- ClashModern Flutter 全量测试 86 项通过；`dart analyze` 无错误。
- ClashNative Flutter 测试 9 项通过；`flutter analyze --no-fatal-infos` 无错误。
- 新增 `nativeapi` 插件后 Windows 构建需要重新生成 CMake 缓存；Native Linux 的旧 CMake 配置还会直接引用已移除的 `tray_manager_plugin` 编译选项，已与 Modern 一致加上目标存在判断。清理缓存后 Windows、Modern Linux、Native Linux release 构建均成功。
- ClashModern Android release 重建成功。升级后首次 Gradle 构建因旧 `file_selector_android` 增量缓存包含重复类失败，删除该生成缓存目录后重新构建通过。
- 已按最新依赖重新打包并校验 ClashModern / ClashNative 的 Windows、Linux 和 Modern Android 产物：Windows Authenticode 均为 `Valid`，Android APK 均由 Layerfield Release 证书签名且通过 16 KiB 对齐，所有 `SHA256SUMS.txt` 校验通过。
- ClashModern Windows 隔离启动 5 秒存活且窗口进程正常。

## 发布影响

ClashModern、ClashNative 的 Windows/Linux/Android 产物已重新打包并校验。Electron 按用户要求取消重打，现有 Electron 安装包未包含本轮依赖与后续 Electron 语言改动；sub-web 新构建产物尚未复制到 `subconverter/web/`。Vue 2 生态与桌面插件 `legacy.dart` 兼容层仍需要未来单独迁移。
