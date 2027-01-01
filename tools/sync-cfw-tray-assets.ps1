#Requires -Version 7.0
# Copy CFW 0.20.21 tray assets from local unpack into gitignored Electron assets (read-only source).
param(
    [string]$ReferenceRoot = (Join-Path $PSScriptRoot '..' '.build' 'cfw-0.20.21-reference'),
    [string]$DestRoot = (Join-Path $PSScriptRoot '..' 'ClashElectron' 'app' 'assets' 'cfw-tray-local')
)

$ErrorActionPreference = 'Stop'
$static = Join-Path $ReferenceRoot 'app-asar' 'dist' 'electron' 'static'
$winTray = Join-Path $static 'tray' 'win'
if (-not (Test-Path -LiteralPath $winTray)) {
    Write-Error "Missing $winTray — unpack CFW per docs/test/cfw-0.20.21-reference.md first."
}

New-Item -ItemType Directory -Force -Path (Join-Path $DestRoot 'tray' 'win') | Out-Null
Get-ChildItem -LiteralPath $winTray -File | Copy-Item -Destination (Join-Path $DestRoot 'tray' 'win') -Force
Copy-Item -LiteralPath (Join-Path $winTray 'tray_normal.ico') -Destination (Join-Path $DestRoot 'tray_normal.ico') -Force
Write-Output "Synced tray assets to $DestRoot"