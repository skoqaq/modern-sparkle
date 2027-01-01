#Requires -Version 7.0
# Isolated ClashElectron dev-tree smoke: CDP up + renderer target (no system install).
param(
    [int]$Port = 19222,
    [int]$WaitSeconds = 12
)

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$app = Join-Path $root 'ClashElectron\app'
$homeDir = Join-Path $env:TEMP "cfw-probe-home-$Port"
$ud = Join-Path $env:TEMP "cfw-probe-ud-$Port"
Remove-Item -Recurse -Force $homeDir, $ud -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force -Path (Join-Path $homeDir 'profiles') | Out-Null

$env:ELECTRON_MIRROR = 'https://npmmirror.com/mirrors/electron/'
$env:CFW_CLASH_HOME = $homeDir

$proc = Start-Process -FilePath 'npx' -ArgumentList @(
    '-y', 'electron@45.8.3', $app,
    "--home=$homeDir",
    "--user-data-dir=$ud",
    "--remote-debugging-port=$Port",
    '--random-port'
) -WorkingDirectory $app -PassThru

try {
    $version = $null
    $deadline = (Get-Date).AddSeconds($WaitSeconds)
    while ((Get-Date) -lt $deadline) {
        try {
            $version = Invoke-RestMethod -Uri "http://127.0.0.1:$Port/json/version" -TimeoutSec 2
            break
        }
        catch {
            Start-Sleep -Milliseconds 500
        }
    }
    if (-not $version) {
        throw "CDP did not listen on port $Port within ${WaitSeconds}s"
    }
    $list = Invoke-RestMethod -Uri "http://127.0.0.1:$Port/json/list" -TimeoutSec 5
    $trayLocal = Test-Path (Join-Path $app 'assets\cfw-tray-local\tray\win\tray_normal.ico')
    [PSCustomObject]@{
        cdpUserAgent  = $version.'User-Agent'
        pageTargets   = @($list | Where-Object { $_.type -eq 'page' }).Count
        rendererUrl   = ($list | Where-Object { $_.type -eq 'page' } | Select-Object -First 1).url
        clashHome     = $homeDir
        trayLocalIco  = $trayLocal
    } | Format-List
}
finally {
    if ($proc -and -not $proc.HasExited) {
        Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
    }
    Get-Process -Name electron -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
}