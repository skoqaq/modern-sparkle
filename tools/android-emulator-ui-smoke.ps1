#Requires -Version 7.0
param(
    [string]$Serial,
    [string]$Apk = 'D:\gerenxiangmu\clashforwindows\ClashModern\app\build\app\outputs\flutter-apk\app-x86_64-release.apk',
    [string]$OutDir = (Join-Path $env:TEMP 'opencode\android-ui-smoke')
)
$ErrorActionPreference = 'Stop'
if (-not $Serial) { throw 'Serial required (emulator only)' }
if ($Serial -notlike 'emulator-*') { throw "Refusing non-emulator serial: $Serial" }
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
function Invoke-Adb([string[]]$AdbArgs) { & adb -s $Serial @AdbArgs }
if (-not (Test-Path $Apk)) { throw "APK missing: $Apk" }
Invoke-Adb @('install', '-r', $Apk)
if ($LASTEXITCODE) { throw "install failed $LASTEXITCODE" }
Invoke-Adb @('shell', 'am', 'force-stop', 'com.clashmodern.clashmodern')
Invoke-Adb @('shell', 'monkey', '-p', 'com.clashmodern.clashmodern', '-c', 'android.intent.category.LAUNCHER', '1') | Out-Null
Start-Sleep -Seconds 6
$pidof = (Invoke-Adb @('shell', 'pidof', 'com.clashmodern.clashmodern') | Out-String).Trim()
$dump = Join-Path $OutDir "$Serial-window.xml"
Invoke-Adb @('shell', 'uiautomator', 'dump', '/sdcard/ui.xml') | Out-Null
Invoke-Adb @('pull', '/sdcard/ui.xml', $dump) | Out-Null
$text = if (Test-Path $dump) { Get-Content -Raw $dump } else { '' }
$needles = @('General','Proxies','Profiles','Logs','Connections','Rules','Settings','Core','常规','代理','配置')
$found = @()
foreach ($n in $needles) { if ($text -like "*$n*") { $found += $n } }
$crash = Invoke-Adb @('logcat', '-d', '-t', '80', '-s', 'AndroidRuntime:E', 'ClashModernCore:E') | Out-String
$result = [ordered]@{
    serial = $Serial
    pid = $pidof
    dumpBytes = if (Test-Path $dump) { (Get-Item $dump).Length } else { 0 }
    foundLabels = $found
    launched = [bool]$pidof
    crashLogTail = ($crash -split "`n" | Select-Object -Last 12) -join "`n"
    ok = [bool]$pidof
}
$path = Join-Path $OutDir "$Serial.json"
$result | ConvertTo-Json -Depth 5 | Set-Content $path -Encoding utf8
Write-Output ($result | ConvertTo-Json -Compress)
if (-not $result.ok) { exit 1 }