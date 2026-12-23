# Windows 安装向导与验证记录

2026-12-23，Windows x64，Inno Setup 7.1.1。截图来自隔离预览包，所需磁盘空间和文件名仅对应测试负载。

![四款安装向导](overview.png)

[Classic 首页](classic-home.png) · [MIUIX 完成页](miuix-finish.png) · [Native 首页](native-home.png) · [Modern 进度页](modern-progress.png)

## 设计与行为

- 首页保留 Inno 的目录选择和校验。左侧 36% 为纯色品牌区，右侧可直接安装，或展开目录和快捷方式。默认只创建开始菜单快捷方式。窗口使用 Inno 字体和 DPI 缩放，实际尺寸由系统决定。
- 安装器启动时选择明暗主题。首页下拉菜单原地切换文案，保留选择。磁盘空间提示保留 Inno 计算的容量，进度页切换为对应语言的阶段名与取消按钮。引擎弹窗和卸载语言仍沿用启动语言。需要统一语言时用 `/LANG=chinesesimp` 或 `/LANG=english`。Inno [禁止安装前执行安装器本身](https://jrsoftware.org/ishelp/topic_isxfunc_exec.htm)。
- 使用本产品卸载注册项的 `InstallLocation` 和 `DisplayVersion` 识别已有安装。升级和重装固定原目录，路径只读、自动换行，可滚动和复制；迁移前请先卸载并保留数据。比较公开版本号，同版或无法解析版本时提供重装。降级需确认，静默降级拒绝执行。
- 准备阶段显示不确定进度；先停止路径匹配的服务，防止服务拉起客户端进程，再关闭目标目录内的产品进程。新安装无对应程序和服务时跳过。复制阶段显示 Inno 进度回调计算的百分比和当前文件。界面保留最近 500 行操作记录，完整引擎日志单独打开。准备失败显示阶段及日志位置，快捷方式写入失败可以重试。
- “完成”只退出向导；仅主动点击“启动”才通过 `ExecAsOriginalUser` 打开程序。静默安装不启动客户端。
- 有用户数据时，卸载先展示可选清理项，默认全部关闭。继续后由 Inno 执行唯一一次最终确认。只有进入 `usUninstall` 才删除服务、快捷方式及选中的数据。Electron 不清理共享 CFW 目录。Native 和 Modern 可单独清理本地配置；Inno 的 [DelTree](https://jrsoftware.org/ishelp/topic_isxfunc_deltree.htm) 不递归进入目录重解析点。`/PURGEUSERDATA` 是显式全量清理；Native 仍走 bridge 的清理入口。

## 维护与验证

`ClashElectron/wizard-setup.iss` 管理样式、图片和日志，`wizard-text.iss` 管理原生消息和任务，`wizard-options.iss` 管理页面与安装阶段，`wizard-cleanup.iss` 管理卸载选项。各产品保留自己的 AppId、文件清单、安装权限和服务路径。`ClashElectron/assets/generate-wizard-images.py` 用 Pillow 从仓库图标生成 PNG，正常打包直接使用已生成的图片。

从仓库根目录运行以下命令。预览测试使用独立 HKCU AppId、临时目录、临时快捷方式和占位文件。测试版在复制阶段短暂停留以便截图，正式脚本没有此延时。

```powershell
pwsh -File ClashElectron/tests/wizard-preview.ps1 -Brand Classic -SwitchLanguage
pwsh -File ClashElectron/tests/wizard-preview.ps1 -Brand MIUIX -Dark
pwsh -File ClashElectron/tests/wizard-preview.ps1 -Brand Native -Language english
pwsh -File ClashElectron/tests/wizard-preview.ps1 -Brand Modern -Language english -Dark
```

| 项目 | 结果 |
|---|---|
| 四个产品入口，动态主题，未签名占位负载 | ISCC 编译通过 |
| 以上四组预览，首页展开、默认快捷方式、安装、重装、模拟旧版本升级、锁定路径、取消更新、拒绝静默降级 | 通过 |
| Classic 首页中文切换至英文，保留目录与快捷方式 | 通过 |
| 四组预览取消卸载、静默卸载保留设置与外部 junction 目标 | 通过 |
| Classic、MIUIX、Modern 预览显式清理数据后外部 junction 目标仍在 | 通过；Native 预览不含真实 bridge，跳过该项 |
| Pillow 生成脚本 Ruff、三个 PowerShell 测试脚本 PSScriptAnalyzer | 通过 |

当前会话没有管理员权限。以上测试未运行正式安装包，未验证 HKLM、真实服务停止与删除、管理员目录 ACL、真实客户端启动、全量文件覆盖、所有 DPI 和高对比度组合。未签名，未更新 `dist/`。
