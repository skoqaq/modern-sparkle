#!/usr/bin/env bash
# Batch E: ClashModern/ClashNative Linux GUI via WSLg. Isolated HOME; does not touch Windows registry/services.
# Non-GUI env dump first: tools/wslg-diag.sh (docs/test/WSLG.md). Do not run this runbook unless WSLg is already interactive.
set -euo pipefail
export HOME="${HOME:-/home/sako}"
REPO="${REPO:-/mnt/d/gerenxiangmu/clashforwindows}"
RUN_ID="${RUN_ID:-$(date +%Y%m%d-%H%M%S)}"
ISO_HOME="$HOME/.cache/cfw-wslg-home-$RUN_ID"
LEGACY_CLONE="${LEGACY_CLONE:-/mnt/c/Users/Kare/AppData/Local/Temp/opencode/cfw-legacy-clone}"
mkdir -p "$ISO_HOME"
export CFW_MODERN_HOME="$ISO_HOME/modern"
export CFW_NATIVE_HOME="$ISO_HOME/native"
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/mnt/wslg/runtime-dir}"
export WAYLAND_DISPLAY="${WAYLAND_DISPLAY:-wayland-0}"
export DISPLAY="${DISPLAY:-:0}"
LOG="$HOME/.cache/cfw-wslg-qa-$RUN_ID.log"
exec > >(tee -a "$LOG") 2>&1
echo "=== WSLg QA run $RUN_ID ==="
echo "HOME=$ISO_HOME WAYLAND=$WAYLAND_DISPLAY DISPLAY=$DISPLAY"
if [[ ! -d "$LEGACY_CLONE/profiles" ]]; then
  echo "Missing legacy clone at $LEGACY_CLONE; run tools/provision-isolated-legacy.ps1 on Windows host first." >&2
  exit 1
fi
BUNDLE="$REPO/ClashModern/app/build/linux/x64/release/bundle"
if [[ ! -x "$BUNDLE/ModernSparkle" ]]; then
  echo "Building Modern Linux bundle..."
  bash "$REPO/ClashModern/tools/build-linux.sh" --skip-tests
fi
file "$BUNDLE/ModernSparkle"
LIBGL_ALWAYS_SOFTWARE="${LIBGL_ALWAYS_SOFTWARE:-1}" \
  "$BUNDLE/ModernSparkle" --home "$CFW_MODERN_HOME" --legacy "$LEGACY_CLONE" &
APP_PID=$!
sleep 10
if kill -0 "$APP_PID" 2>/dev/null; then
  echo "PASS modern cold boot (pid=$APP_PID)"
  kill "$APP_PID" || true
else
  echo "FAIL modern exited early" >&2
  exit 1
fi
echo "log: $LOG"
