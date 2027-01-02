# 测试环境矩阵（执行中）

| 平台 | 版本 | 设备 / 运行时 | 隔离方式 | 真实配置副本 | 系统级 (L2) |
| :--- | :--- | :--- | :--- | :--- | :--- |
| Android 手机 | `2027.01.001` | AVD **`Pixel_9_Pro`**（`emulator-5556` 等） | 仅模拟器；`adb -s <serial>`；**禁用无线真机** | `%TEMP%\opencode\cfw-legacy-clone` + manifest | VPN：**模拟器内** |
| Android 平板 | `2027.01.001` | AVD **`Pixel_Tablet`** | 同上，独立快照 | 同上副本 | 同上 |
| Windows Modern | `2027.01.001` setup/portable | **VMware 快照 `win10`** | `CFW_MODERN_HOME` / `--home` + 动态端口；**不用 Sandboxie 做 L2** | `--legacy` 指向 clone | **VM 内**：系统代理/TUN/服务 |
| Windows Native | 同上 | VMware **`win10`** | `CFW_NATIVE_HOME` | clone | VM：`--service` 仅 VM |
| Windows Electron | Classic/MIUIX setup | VMware **`win10`** | `--user-data-dir` 临时 | clone profiles | VM：安装/升级/代理 |
| WSLg（批次 E） | deb/AppImage 或 bundle | **宿主 WSL2 + WSLg**（Debian `sako`） | `~/.cache/cfw-wslg-home-*`；`WAYLAND_DISPLAY` / `DISPLAY` | clone 经 `/mnt/c/.../cfw-legacy-clone` | 代理仅 Linux shell；**不写 Windows 注册表** |

## 宿主污染锚点

- Live 锚点文件 SHA-256：`8B708E54E9FFCCA60CBEF65E5D5211B53DA67A1D258022A6AEC28FDF6404542D`（`profiles/1796993576388.yml`）
- Provision：`pwsh -File tools/provision-isolated-legacy.ps1`
- 快照：`pwsh -File tools/host-pollution-snapshot.ps1 -Label <before|after>`

## VMware vs Sandboxie-Plus

| 场景 | VMware + 快照 | Sandboxie-Plus |
| :--- | :--- | :--- |
| Inno 安装 / Program Files / DelTree | ✅ | ❌ 不可靠 |
| Windows 服务 / TAP / TUN / 内核路由 | ✅ | ❌ |
| 系统代理（注册表 WinINET） | ✅ + 备份恢复 | ⚠️ 部分 |
| L0 应用 UI + 隔离 home | ✅ | ⚠️ 可作附加层 |

**结论：L2 与 D/F 必须在 VMware 快照 `win10` 内恢复后执行；Sandboxie 不得作为唯一隔离。**

## 宿主构建：虚拟内存

- 脚本：`pwsh -File tools/set-pagefile-automatic.ps1`（管理员，改为系统管理页面文件）
- 缓解 Rust/Flutter 并行构建的 commit 上限（`os error 1455`）；必要时重启后再跑全量编译。

## WSLg 诊断

- 只读探测（不启 GUI、不改代理/TUN）：`wsl -d Debian -e bash -lc 'export HOME=/home/sako; bash tools/wslg-diag.sh'`
- X11 / Wayland / RAIL 复现：`docs/test/wslg.md`（`tools/wslg-diag.sh --repro`）
