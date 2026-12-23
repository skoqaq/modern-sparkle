#!/usr/bin/env bash
# WSL convenience wrapper: the Electron build itself is single-OS (Windows PowerShell 7).
# See ClashElectron/prepare.ps1. Extra arguments are forwarded (e.g. -SkipSign, -NoInno).
set -euo pipefail
cd "$(dirname "$0")/.."
pwsh='/mnt/c/Program Files/PowerShell/7/pwsh.exe'
exec "$pwsh" -NoProfile -File "$(wslpath -w ClashElectron/prepare.ps1)" "$@"
