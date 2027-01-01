# WSLg 诊断与 X11 / Wayland 复现

只读。不改 Windows 注册表、WinINET 代理、TUN/TAP，不碰 live `~/.config/clash`。
WSLg 未处于交互会话时，不要启动长时间 GUI（会抢空闲桌面）。

发行版：Debian 13（`sako`），`HOME=/home/sako`，virtiofs `/mnt/d`。
隔离 home：`~/.cache/cfw-wslg-home-*`。环境矩阵见 [ENV_MATRIX.md](ENV_MATRIX.md)。

## 非 GUI 探测

Windows 宿主：

```text
wsl -d Debian -e bash -lc 'export HOME=/home/sako; echo; echo WAYLAND=$WAYLAND_DISPLAY DISPLAY=$DISPLAY XDG=$XDG_SESSION_TYPE; uname -a'
wsl -d Debian -e bash -lc 'export HOME=/home/sako; bash tools/wslg-diag.sh'
```

脚本在仓库 `tools/wslg-diag.sh`：打印 `DISPLAY` / `WAYLAND_DISPLAY` / `XDG_SESSION_TYPE`、`/mnt/wslg/versions.txt`、weston/pulse 日志与进程、套接字。`--repro` 只打复现说明。

`verdict=OK`：WSL + `/mnt/wslg` + Wayland 或 X11 套接字。weston / Xwayland / pulse 跑在 WSLg **system distro**，Debian 里 `pgrep -x weston` 为空是正常的，以套接字和 `weston.log` 为准。
`verdict=DEGRADED`：在 WSL 内但套接字缺失。
`verdict=MISSING`：不在 WSL 或 `/mnt/wslg` 不存在。

## Wayland（WSLg 默认）

| 变量 | 典型值 |
| :--- | :--- |
| `WAYLAND_DISPLAY` | `wayland-0` |
| `DISPLAY` | `:0`（旁边仍有 Xwayland） |
| `XDG_RUNTIME_DIR` | `/mnt/wslg/runtime-dir` |
| `PULSE_SERVER` | `unix:/mnt/wslg/PulseServer` |
| `GDK_BACKEND` | `wayland` 或留空 |

RAIL 窗口在 Windows 侧没有 X11 `WM_NAME`。`xdotool search --name` 会空。用 `EnumWindows` 找标题 `ClashModern (Debian)` / `Clash for Windows`。

`PrintWindow` 对 RAIL hwnd 得到空白帧，改用 `BitBlt` / `Graphics.CopyFromScreen`（窗口需未被挡住）。

`SetForegroundWindow` 经常无效。先 ALT `keybd_event`，再 `SetWindowPos` `HWND_TOPMOST` → `HWND_NOTOPMOST`（`SWP_NOMOVE|SWP_NOSIZE`），然后 `SetForegroundWindow`。

## X11（强制 Gdk X / Xwayland）

与 `ClashNative/tests/layout.py` 一致：

```text
GDK_BACKEND=x11
WAYLAND_DISPLAY=
DISPLAY=:0
```

GTK CSD 的 `_NET_FRAME_EXTENTS` 大约 32px 高。`xdotool --window` 坐标相对 X drawable（含标题栏）；从 Flutter 内容坐标点选时 Y 要加 32，或先读 `xprop _NET_FRAME_EXTENTS`。不要把截图像素直接当 xdotool 坐标。

私有 Xephyr/Xvfb 与 WSLg 的 Xwayland/RAIL 不是同一栈，不能互相当证据。

## GUI 冷启动（仅已有交互 WSLg 时）

`tools/wslg-qa-runbook.sh`：隔离 `HOME`，`LIBGL_ALWAYS_SOFTWARE=1`，不写 Windows 代理。需要 Linux bundle 与 `provision-isolated-legacy.ps1` 的 clone。
