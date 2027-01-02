# Clash for Windows Native

Native 2027.01.001 面向 Windows x64 和 Linux x64，界面、功能与订阅目录以 Windows 安装版 CFW 0.20.21 为基准。安装包位于 `dist`，真实窗口截图位于 `dist/screenshots`。

## 配置与订阅

应用首次启动时读取用户主目录下的 `.config/clash`，并按 `cfw-settings.yaml` 的 `profilePath` 查找原版订阅清单。应用默认在自己的配置目录保存一份副本，保留 `list.yml` 的顺序、当前条目、代理组选择和订阅元数据。

在 **Core（内核）** → **内核与配置** → **关联订阅目录** 选择包含 `list.yml` 的文件夹，可直接共用旧订阅。Windows 使用目录符号链接或 NTFS 目录联接，Linux 使用符号链接。共用后，重命名、刷新和删除都会写入所选目录。在 **Core（内核）** → **内核与配置** → **导入订阅配置** 会切回独立副本，并备份此前的清单或链接；目录备份位于应用配置目录。

订阅刷新时，应用合并旧版 `.base.yml` 和 `.change.yml`。如果双方修改同一行，当前可用配置继续运行，可在 **Profiles** → **Edit** 处理冲突。默认语言为英文，可在 **Core（内核）** → **语言** 选择 English 或简体中文。

**Profiles** 的订阅右键菜单按 0.20.21 的条目顺序和可见条件显示：有主页的远程订阅有 14 项，普通远程订阅有 13 项，本地文件默认有 9 项。选择 **Proxies** 可拖动节点调整代理组；选择 **Rules** 可筛选、添加、排序和删除规则。保存时，应用检查编辑期间文件是否被更新。

Windows 服务管理使用 PowerShell 7 x64，支持标准安装位置和 PATH 中的 `pwsh.exe`。**Windows Service Mode** 通过 SCM 启动安装包内的 Mihomo，以独立服务账号运行。在 Windows 上切换到下载的新内核前，先关闭服务模式。**Linux Service Mode** 使用当前用户的 systemd 服务管理器。TUN 权限取决于操作系统和账号权限。

## 设置

**Settings** 右侧的分组索引支持悬停展开和点击跳转。Windows 有 16 个原版分组，Linux 有 15 个。**General** 的 **Clash Core** 行提供最终配置预览、通过核心查询 DNS 和本地 Script Test，Windows 还提供防火墙规则操作。**Script** 按钮和脚本快捷键打开本地 Starlark 测试窗口，实际连接使用官方 Mihomo 的 Global、Rule 或 Direct 模式。脚本测试可读取文本、YAML 和内联规则集，MRS 二进制规则集暂不支持。**Core** 页整合内核版本检查、更新与回滚、配置校验、重启内核、打开日志与配置目录、关联或导入订阅目录以及中英文切换。新版本标记检查用户 Downloads 目录中的 Native 安装包。

JavaScript 混合配置导出 `parse`，托盘脚本和自定义操作导出 `run`。脚本在 Goja 中运行，可使用 YAML、控制台日志和 HTTP GET。依赖 Node.js、Electron 或完整 Axios 的脚本需要适配。本地子进程设置在下次启动时生效。

## Windows 安装

1. 打开安装包，点击 **下一步**。
2. 在目标位置页填写安装路径，或点击 **浏览** 选择路径，然后点击 **安装**。
3. 在完成页按需勾选三个复选框：创建桌面快捷方式、创建开始菜单快捷方式、启动应用。

## 构建

`desktop` 是 Flutter 界面，`bridge` 是管理 Mihomo 和订阅的 Go 程序，`system` 是 Rust 系统集成。此版使用 Flutter 3.50.4、Go 1.27.5 和 rustup 工具链，在对应系统上运行 `pwsh -File tools/build.ps1`。

Linux 编译全局快捷键插件需要 `libkeybinder-3.0-dev`。在 Windows 挂载目录打包时，`fakeroot` 用于记录 Debian 文件权限。Linux 打包运行 `bash tools/package-linux.sh desktop/build/linux/x64/release/bundle .build/components/linux`；组件目录中需要有 Mihomo 和 `Country.mmdb`。

Windows 安装包由 PowerShell 7 脚本 `tools/package-windows.ps1` 生成。参数对应关系如下：

- `-UI`：Flutter Release 输出。
- `-Components`：内核组件目录。
- `-CRT`：VC x64 运行库。
- `-ISCC`：Inno Setup 编译器（含 `ChineseSimplified.isl`）。
- `-LoopbackHelper`：可选，指定原版的 `EnableLoopback.exe`。

脚本通过 Windows PowerShell 7 调用本机签名证书签名，保留有效的第三方签名。

`tests/core_flow.py` 在临时数据目录内测试实际 Mihomo、旧订阅迁移和共享目录；`--service` 会实际安装、验证并移除重写版服务。Windows 服务测试从实际安装目录的 `native` 子目录运行。在自定义安装位置，SCM 使用的运行文件另存于 `Program Files\CFW Native Service`。

Windows 安装包和随包 EXE、DLL、PowerShell 脚本可验证内嵌签名。安装目录中的 `resources.cat` 使用发行证书签名，覆盖 Flutter AOT 文件、字体、图标和数据库等随包内容。在 PowerShell 7 中使用以下命令复查安装目录：

```powershell
$dir = Join-Path $env:ProgramFiles 'CFW Native'
Get-AuthenticodeSignature (Join-Path $dir 'resources.cat')
Test-FileCatalog -Path $dir -CatalogFilePath (Join-Path $dir 'resources.cat') -FilesToSkip 'unins000.exe','unins000.dat','unins000.msg','resources.cat'
```
