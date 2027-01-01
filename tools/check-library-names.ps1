#Requires -Version 7.0
# Mapping + allowlist for compiled library names. Does not rename anything.
# Pair with docs/PACKAGING_NAMES.md (release artifacts) and this table (in-bundle libs).
[CmdletBinding()]
param(
    [string]$Root = (Split-Path -Parent $PSScriptRoot),
    [switch]$Strict
)

$ErrorActionPreference = 'Stop'

$mustKeep = @(
    'clashmodern_core.dll',
    'libclashmodern_core.so',
    'libclashmodern_core.dylib',
    'libclash.so',
    'mihomo',
    'mihomo.exe',
    'wintun.dll',
    'MihomoService.exe',
    'clashmodern-service.exe',
    'clashmodern-service',
    'cfw-bridge',
    'cfw-bridge.exe',
    'cfw-system',
    'cfw-system.exe'
)

# crate / go module -> on-disk name -> typical bundle path
$map = @(
    [pscustomobject]@{ Ecosystem = 'cargo'; Crate = 'clashmodern_core'; Windows = 'clashmodern_core.dll'; Linux = 'libclashmodern_core.so'; Mac = 'libclashmodern_core.dylib'; Bundle = 'app root (Win) or lib/ (Linux)'; Notes = 'dart:ffi; do not put DLL under native/' },
    [pscustomobject]@{ Ecosystem = 'cargo'; Crate = 'clashmodern-service'; Windows = 'clashmodern-service.exe'; Linux = 'clashmodern-service'; Mac = ''; Bundle = 'native/ or CFWModern service dir'; Notes = 'SCM host CFWModernMihomo' },
    [pscustomobject]@{ Ecosystem = 'cargo'; Crate = 'ClashElectron/service'; Windows = 'MihomoService.exe'; Linux = ''; Mac = ''; Bundle = 'resources/maintenance/'; Notes = 'SCM CFWMihomoClassic/MIUIX' },
    [pscustomobject]@{ Ecosystem = 'cargo'; Crate = 'cfw-system'; Windows = 'cfw-system.exe'; Linux = 'cfw-system'; Mac = ''; Bundle = 'native/ or CFW Native Service'; Notes = 'ClashNative helper' },
    [pscustomobject]@{ Ecosystem = 'go'; Crate = 'ClashNative/bridge'; Windows = 'cfw-bridge.exe'; Linux = 'cfw-bridge'; Mac = ''; Bundle = 'beside Flutter exe'; Notes = 'stdio JSON' },
    [pscustomobject]@{ Ecosystem = 'go-jni'; Crate = 'ClashModern/android_core'; Windows = ''; Linux = ''; Mac = ''; Bundle = 'jniLibs/<abi>/libclash.so'; Notes = 'Android VPN; not clashmodern_core' },
    [pscustomobject]@{ Ecosystem = 'prebuilt'; Crate = 'mihomo'; Windows = 'mihomo.exe'; Linux = 'mihomo'; Mac = ''; Bundle = 'native/ or resources/static'; Notes = 'v1.19.36 pinned' },
    [pscustomobject]@{ Ecosystem = 'prebuilt'; Crate = 'wintun'; Windows = 'wintun.dll'; Linux = ''; Mac = ''; Bundle = 'native/'; Notes = '0.14.1; CN=WireGuard LLC' }
)

Write-Host '=== compiled library mapping (do not batch-rename) ==='
$map | Format-Table -AutoSize
Write-Host 'must-keep names:'
$mustKeep | ForEach-Object { Write-Host "  $_" }

$stale = @()
$searchRoots = @(
    (Join-Path $Root 'ClashModern'),
    (Join-Path $Root 'ClashNative'),
    (Join-Path $Root 'ClashElectron'),
    (Join-Path $Root 'dist')
) | Where-Object { Test-Path -LiteralPath $_ }

foreach ($r in $searchRoots) {
    Get-ChildItem -LiteralPath $r -Recurse -File -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -notmatch '\\(\.build|target|node_modules|\.git)\\' } |
        ForEach-Object {
            if ($_.Name -eq 'clashmodern_core.dll' -and $_.DirectoryName -match '\\native$') {
                $stale += $_.FullName
            }
        }
}

if ($stale.Count) {
    Write-Host 'stale native/clashmodern_core.dll copies:'
    $stale | ForEach-Object { Write-Host "  $_" }
    if ($Strict) { throw "$($stale.Count) stale library paths" }
}

Write-Host 'library names: mapping printed'
