#Requires -Version 7.0
# Read-only SHA-256 inventory for goal-audit track A (no installer execution).
param(
    [string]$OutJson = '',
    [switch]$Quiet
)

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path

$entries = [System.Collections.Generic.List[object]]::new()

function Add-IconRow {
    param([string]$Product, [string]$Surface, [string]$RelativePath, [string]$Notes = '')
    $full = Join-Path $root $RelativePath
    $row = [ordered]@{
        product  = $Product
        surface  = $Surface
        path     = $RelativePath
        exists   = (Test-Path -LiteralPath $full)
        sha256   = $null
        bytes    = $null
        notes    = $Notes
    }
    if ($row.exists) {
        $fi = Get-Item -LiteralPath $full
        $row.bytes = $fi.Length
        $row.sha256 = (Get-FileHash -LiteralPath $full -Algorithm SHA256).Hash
    }
    $entries.Add([pscustomobject]$row) | Out-Null
}

Add-IconRow 'ClashElectron' 'win-installer-ico' 'ClashElectron/app/assets/app.ico'
Add-IconRow 'ClashElectron' 'win-tray-shipped' 'ClashElectron/app/assets/app.ico' 'default tray candidate before local CFW sync'
Add-IconRow 'ClashElectron' 'win-tray-local-cfw' 'ClashElectron/app/assets/cfw-tray-local/tray/win/tray_normal.ico' 'gitignored; optional sync'
Add-IconRow 'ClashNative' 'win-window-ico' 'ClashNative/desktop/windows/runner/resources/app_icon.ico'
Add-IconRow 'ClashModern' 'win-window-ico' 'ClashModern/app/windows/runner/resources/app_icon.ico'
Add-IconRow 'ClashModern' 'linux-tray-pack' 'ClashModern/app/assets/tray-diamond.png' 'deb/appimage desktop icon'
foreach ($dpi in @('mdpi', 'hdpi', 'xhdpi', 'xxhdpi', 'xxxhdpi')) {
    Add-IconRow 'ClashModern' "android-mipmap-$dpi" "ClashModern/app/android/app/src/main/res/mipmap-$dpi/ic_launcher.png"
}
Add-IconRow 'CFW-reference' 'win-window-ico' '.build/cfw-0.20.21-reference/static/icon.ico' 'unpack path; may be absent'
Add-IconRow 'CFW-reference' 'win-tray-ico' '.build/cfw-0.20.21-reference/static/tray/win/tray_normal.ico' 'unpack path; may be absent'

if ($OutJson) {
    $parent = Split-Path -Parent $OutJson
    if ($parent) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
    $entries | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $OutJson -Encoding utf8
    if (-not $Quiet) { Write-Output $OutJson }
}
else {
    $entries | Format-Table product, surface, exists, sha256, bytes -AutoSize
}