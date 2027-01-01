#!/usr/bin/env bash
# Read-only WSLg / X11 / Wayland diagnostic.
# Does not launch GUI apps, does not touch system proxy, TUN, routing, or ~/.config/clash.
# Run inside Debian 13 (sako):  export HOME=/home/sako
# From Windows:                 wsl -d Debian -e bash -lc 'export HOME=/home/sako; bash tools/wslg-diag.sh'
set -uo pipefail

usage() {
  cat <<'EOF'
Usage: wslg-diag.sh [--repro] [--help]

  (default)  dump DISPLAY / WAYLAND / WSLg / weston / pulse (no GUI)
  --repro    print X11 vs Wayland reproduction notes only
  --help     this text

Never: Windows registry, WinINET proxy, TUN/TAP, live CFW, or long GUI apps.
GUI cold-boot (only on an already-up WSLg session): tools/wslg-qa-runbook.sh
EOF
}

print_repro() {
  cat <<'EOF'
== X11 vs Wayland reproduction (WSLg) ==

Distro: Debian 13 (trixie), user sako, HOME=/home/sako, virtiofs /mnt/d.
Isolation: CFW_MODERN_HOME / CFW_NATIVE_HOME under ~/.cache/cfw-wslg-home-* ;
legacy catalog via clone (not ~/.config/clash). Linux-shell proxy only.
Do not write Windows registry, enable TUN/TAP, or steal an idle desktop session.

0) Non-GUI probe (safe while the host session is idle)
   wsl -d Debian -e bash -lc 'export HOME=/home/sako; echo; echo WAYLAND=$WAYLAND_DISPLAY DISPLAY=$DISPLAY XDG=$XDG_SESSION_TYPE; uname -a'
   wsl -d Debian -e bash -lc 'export HOME=/home/sako; cd /mnt/d/gerenxiangmu/clashforwindows && bash tools/wslg-diag.sh'

1) Wayland (WSLg default)
   WAYLAND_DISPLAY=wayland-0
   DISPLAY=:0                    # Xwayland still exists beside Weston
   XDG_RUNTIME_DIR=/mnt/wslg/runtime-dir
   PULSE_SERVER=unix:/mnt/wslg/PulseServer
   GDK_BACKEND=wayland           # or unset; GTK prefers Wayland
   LIBGL_ALWAYS_SOFTWARE=1       # optional; Mesa on WSLg is flaky

   RAIL windows on the Windows host do not carry X11 WM_NAME.
   xdotool search --name fails. Find the hwnd with Windows EnumWindows
   looking for title "ClashModern (Debian)" / "Clash for Windows".

   PrintWindow(hwnd) of a WSLg RAIL window is blank. Capture with BitBlt
   / Graphics.CopyFromScreen after the window is unobscured.

   SetForegroundWindow often no-ops. Sequence:
     keybd_event(VK_MENU) down/up (ALT),
     SetWindowPos HWND_TOPMOST then HWND_NOTOPMOST (SWP_NOMOVE|SWP_NOSIZE),
     then SetForegroundWindow.

2) X11 (force Xwayland / Gdk X backend)
   GDK_BACKEND=x11
   WAYLAND_DISPLAY=              # empty, as in ClashNative/tests/layout.py
   DISPLAY=:0                    # WSLg Xwayland, not Xephyr/Xvfb
   xdotool / xwininfo work only if an X window is actually mapped.

   GTK CSD frame extents shift xdotool --window coordinates by ~32px on Y.
   Content-space (Flutter) clicks must add that titlebar height, or read
   _NET_FRAME_EXTENTS via xprop. Do not assume screenshot pixels == xdotool.

   A nested Xephyr/Xvfb session is a different stack from WSLg Xwayland;
   do not treat layout.py (GDK_BACKEND=x11, WAYLAND_DISPLAY="") on a
   private Xvfb as a WSLg RAIL result.

3) GUI cold boot (manual; skip if WSLg is not already interactive)
   Isolated HOME, no Windows proxy/TUN: tools/wslg-qa-runbook.sh
   Requires a Linux bundle at ClashModern/app/build/linux/x64/release/bundle
   and a legacy clone (tools/provision-isolated-legacy.ps1).

4) Verdicts
   OK        WSL + /mnt/wslg + Wayland or X11 socket
             (weston/Xwayland/pulse run in the WSLg system distro;
             Debian pgrep -x is expected empty)
   DEGRADED  WSL up but WSLg sockets missing
   MISSING   not WSL, or /mnt/wslg absent
EOF
}

if [[ "${1:-}" == --help || "${1:-}" == -h ]]; then
  usage
  exit 0
fi
if [[ "${1:-}" == --repro ]]; then
  print_repro
  exit 0
fi
if [[ "${1:-}" != "" ]]; then
  usage >&2
  exit 2
fi

export HOME="${HOME:-/home/sako}"

have() { command -v "$1" >/dev/null 2>&1; }

section() { printf '\n== %s ==\n' "$1"; }

present() {
  local p="$1"
  if [[ -e "$p" ]]; then
    if [[ -L "$p" ]]; then
      printf 'present  %s -> %s\n' "$p" "$(readlink "$p" 2>/dev/null || true)"
    else
      printf 'present  %s\n' "$p"
    fi
    return 0
  fi
  if [[ -L "$p" ]]; then
    printf 'dangling %s -> %s\n' "$p" "$(readlink "$p" 2>/dev/null || true)"
    return 1
  fi
  printf 'missing  %s\n' "$p"
  return 1
}

echo "=== WSLg diagnostic (read-only, no GUI / proxy / TUN) ==="
echo "date=$(date -Is 2>/dev/null || date)"
echo "HOME=$HOME"
echo "pwd=$(pwd)"

section "environment"
printf 'DISPLAY=%s\n' "${DISPLAY-}"
printf 'WAYLAND_DISPLAY=%s\n' "${WAYLAND_DISPLAY-}"
printf 'XDG_SESSION_TYPE=%s\n' "${XDG_SESSION_TYPE-}"
printf 'XDG_RUNTIME_DIR=%s\n' "${XDG_RUNTIME_DIR-}"
printf 'PULSE_SERVER=%s\n' "${PULSE_SERVER-}"
printf 'GDK_BACKEND=%s\n' "${GDK_BACKEND-}"
printf 'LIBGL_ALWAYS_SOFTWARE=%s\n' "${LIBGL_ALWAYS_SOFTWARE-}"
printf 'WSL_DISTRO_NAME=%s\n' "${WSL_DISTRO_NAME-}"
printf 'WSL_INTEROP=%s\n' "${WSL_INTEROP-}"
printf 'WSLG_FOREGROUND_APP=%s\n' "${WSLG_FOREGROUND_APP-}"
uname -a 2>/dev/null || true
if [[ -r /etc/os-release ]]; then
  # shellcheck disable=SC1091
  . /etc/os-release
  printf 'os=%s %s\n' "${ID:-}" "${VERSION_ID:-}"
fi
printf 'id=%s\n' "$(id 2>/dev/null || true)"

IS_WSL=0
if [[ -n "${WSL_DISTRO_NAME-}" ]] || grep -qiE 'microsoft|wsl' /proc/version 2>/dev/null; then
  IS_WSL=1
fi
printf 'wsl=%s\n' "$([[ "$IS_WSL" -eq 1 ]] && echo yes || echo no)"
if [[ -r /proc/version ]]; then
  tr -d '\0' </proc/version
  echo
fi

section "wslg version-ish files"
present /mnt/wslg/versions.txt || true
if [[ -r /mnt/wslg/versions.txt ]]; then
  cat /mnt/wslg/versions.txt
fi
present /usr/lib/wsl/lib/libdxcore.so || true
present /usr/lib/wsl/lib/libd3d12.so || true
if [[ -d /usr/lib/wsl ]]; then
  echo "-- /usr/lib/wsl (names) --"
  ls -1 /usr/lib/wsl 2>/dev/null | head -n 40 || true
fi
if have dpkg-query; then
  echo "-- user-distro dpkg (compositor packages often live in the WSLg system distro) --"
  dpkg-query -W -f '${Package} ${Version}\n' weston xwayland pulseaudio 2>/dev/null || true
fi

section "/mnt/wslg"
if [[ -d /mnt/wslg ]]; then
  echo "mounted  /mnt/wslg"
  ls -la /mnt/wslg 2>/dev/null | head -n 40 || true
else
  echo "missing  /mnt/wslg"
fi
present /mnt/wslg/.X11-unix || true
present /mnt/wslg/PulseServer || true
present /mnt/wslg/runtime-dir || true
present /mnt/wslg/weston.log || true
present /mnt/wslg/pulseaudio.log || true
present /mnt/wslg/stderr.log || true
present /mnt/wslg/stderr || true
if [[ -d /mnt/wslg/runtime-dir ]]; then
  echo "-- /mnt/wslg/runtime-dir --"
  ls -la /mnt/wslg/runtime-dir 2>/dev/null | head -n 40 || true
fi

section "wayland"
RUNTIME="${XDG_RUNTIME_DIR:-/mnt/wslg/runtime-dir}"
WDISP="${WAYLAND_DISPLAY:-wayland-0}"
printf 'runtime_dir=%s\n' "$RUNTIME"
present "$RUNTIME" || true
present "$RUNTIME/$WDISP" || true
present "$RUNTIME/$WDISP.lock" || true
if [[ -d "$RUNTIME" ]]; then
  echo "-- runtime-dir --"
  ls -la "$RUNTIME" 2>/dev/null | head -n 40 || true
fi

section "x11"
present /tmp/.X11-unix || true
present /tmp/.X11-unix/X0 || true
present /mnt/wslg/.X11-unix/X0 || true
if [[ -d /tmp/.X11-unix ]]; then
  ls -la /tmp/.X11-unix 2>/dev/null || true
fi
if [[ -d /mnt/wslg/.X11-unix ]]; then
  ls -la /mnt/wslg/.X11-unix 2>/dev/null || true
fi

section "pulse"
present /mnt/wslg/PulseServer || true
present "$RUNTIME/pulse" || true
present "$RUNTIME/pulse/native" || true
present /mnt/wslg/runtime-dir/pulse/native || true
if [[ -d "$RUNTIME/pulse" ]]; then
  ls -la "$RUNTIME/pulse" 2>/dev/null | head -n 20 || true
fi
if [[ -d /mnt/wslg/runtime-dir/pulse ]]; then
  echo "-- /mnt/wslg/runtime-dir/pulse --"
  ls -la /mnt/wslg/runtime-dir/pulse 2>/dev/null | head -n 20 || true
fi

section "weston / compositor / pulse processes"
echo "note: weston, Xwayland, and pulse usually run in the WSLg system distro;"
echo "      Debian pgrep -x is expected empty. Prefer sockets + weston.log."
# Exact comm match only. Do not pgrep -f (matches this script's command line).
found_weston=0
found_pulse=0
found_xwayland=0
found_xwayland_log=0
if have ps; then
  while IFS= read -r line; do
    printf '%s\n' "$line"
    case "$line" in
      *" weston "*|*" weston") found_weston=1 ;;
    esac
    case "$line" in
      *" pulseaudio "*|*" pulseaudio") found_pulse=1 ;;
    esac
    case "$line" in
      *" Xwayland "*|*" Xwayland") found_xwayland=1 ;;
    esac
  done < <(ps -eo pid=,comm=,args= 2>/dev/null | awk '$2 ~ /^(weston|pulseaudio|Xwayland)$/ {print}')
  if [[ "$found_weston" -eq 0 && "$found_pulse" -eq 0 && "$found_xwayland" -eq 0 ]]; then
    echo "(none of weston / pulseaudio / Xwayland in this pid namespace)"
  fi
else
  echo "ps not available"
fi
if have pgrep; then
  echo "-- pgrep -x (user distro) --"
  pgrep -x weston >/dev/null 2>&1 && echo "weston pid(s): $(pgrep -x weston | tr '\n' ' ')" && found_weston=1 || echo "weston: none"
  pgrep -x pulseaudio >/dev/null 2>&1 && echo "pulseaudio pid(s): $(pgrep -x pulseaudio | tr '\n' ' ')" && found_pulse=1 || echo "pulseaudio: none"
  pgrep -x Xwayland >/dev/null 2>&1 && echo "Xwayland pid(s): $(pgrep -x Xwayland | tr '\n' ' ')" && found_xwayland=1 || echo "Xwayland: none"
fi

section "log tails (weston / pulse)"
if [[ -r /mnt/wslg/weston.log ]]; then
  echo "-- weston.log (last 15) --"
  tail -n 15 /mnt/wslg/weston.log 2>/dev/null || true
  if grep -E 'Spawned Xwayland|starting weston|RDP backend' /mnt/wslg/weston.log >/dev/null 2>&1; then
    found_xwayland_log=1
    echo "-- weston.log compositor evidence --"
    grep -E 'Spawned Xwayland|starting weston|RDP backend' /mnt/wslg/weston.log | tail -n 8 || true
  fi
else
  echo "no weston.log"
fi
if [[ -r /mnt/wslg/pulseaudio.log ]]; then
  echo "-- pulseaudio.log (last 10) --"
  tail -n 10 /mnt/wslg/pulseaudio.log 2>/dev/null || true
else
  echo "no pulseaudio.log"
fi

section "host tools (presence only; not invoked against a window)"
for t in xdotool xwininfo xprop xrandr grim convert wayland-info weston-info wlr-randr pactl; do
  if have "$t"; then
    printf 'have  %s (%s)\n' "$t" "$(command -v "$t")"
  else
    printf 'lack  %s\n' "$t"
  fi
done

section "isolation reminder"
echo "This script does not change proxy, TUN, routes, or ~/.config/clash."
echo "Live CFW / Windows services must stay untouched."
echo "Do not run tools/wslg-qa-runbook.sh unless WSLg is already interactive."

WSLG_MOUNT=0
[[ -d /mnt/wslg ]] && WSLG_MOUNT=1
WAYLAND_SOCK=0
[[ -S "$RUNTIME/$WDISP" || -e "$RUNTIME/$WDISP" || -e "/mnt/wslg/runtime-dir/$WDISP" ]] && WAYLAND_SOCK=1
X11_SOCK=0
[[ -e /tmp/.X11-unix/X0 || -e /mnt/wslg/.X11-unix/X0 ]] && X11_SOCK=1
PULSE_SOCK=0
[[ -e /mnt/wslg/PulseServer || -e /mnt/wslg/runtime-dir/pulse/native || -e "$RUNTIME/pulse/native" ]] && PULSE_SOCK=1

verdict=MISSING
# weston/Xwayland pids live in the WSLg system distro; sockets + mount are enough.
if [[ "$IS_WSL" -eq 1 && "$WSLG_MOUNT" -eq 1 && ( "$WAYLAND_SOCK" -eq 1 || "$X11_SOCK" -eq 1 ) ]]; then
  verdict=OK
elif [[ "$IS_WSL" -eq 1 ]]; then
  verdict=DEGRADED
fi

section "SUMMARY"
printf 'wsl=%s\n' "$([[ "$IS_WSL" -eq 1 ]] && echo yes || echo no)"
printf 'wslg_mount=%s\n' "$([[ "$WSLG_MOUNT" -eq 1 ]] && echo yes || echo no)"
printf 'wayland_socket=%s\n' "$([[ "$WAYLAND_SOCK" -eq 1 ]] && echo yes || echo no)"
printf 'x11_socket=%s\n' "$([[ "$X11_SOCK" -eq 1 ]] && echo yes || echo no)"
printf 'weston_user_ns=%s\n' "$([[ "$found_weston" -eq 1 ]] && echo yes || echo no)"
printf 'xwayland_user_ns=%s\n' "$([[ "$found_xwayland" -eq 1 ]] && echo yes || echo no)"
printf 'xwayland_log=%s\n' "$([[ "$found_xwayland_log" -eq 1 ]] && echo yes || echo no)"
printf 'pulse_user_ns=%s\n' "$([[ "$found_pulse" -eq 1 ]] && echo yes || echo no)"
printf 'pulse_socket=%s\n' "$([[ "$PULSE_SOCK" -eq 1 ]] && echo yes || echo no)"
printf 'DISPLAY=%s\n' "${DISPLAY-}"
printf 'WAYLAND_DISPLAY=%s\n' "${WAYLAND_DISPLAY-}"
printf 'XDG_SESSION_TYPE=%s\n' "${XDG_SESSION_TYPE-}"
printf 'verdict=%s\n' "$verdict"

echo
print_repro

case "$verdict" in
  OK) exit 0 ;;
  DEGRADED) exit 0 ;;
  *) exit 1 ;;
esac
