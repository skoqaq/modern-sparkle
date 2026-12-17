#!/usr/bin/env bash
set -euo pipefail
script=$(wslpath -w "$(dirname "$(realpath "$0")")/sign.ps1")
binary=$(wslpath -w "$(realpath "$1")")
'/mnt/c/Program Files/PowerShell/7/pwsh.exe' -NoProfile -File "$script" -File "$binary"
