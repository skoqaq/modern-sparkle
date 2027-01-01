#Requires -Version 7.0
# Dry-run leftover inventory after a supposed upgrade/uninstall.
# READ ONLY: no sc stop/delete, no registry writes, no Remove-Item, no installer.
# Refuses live CFW Program Files and does not enumerate ~/.config/clash profiles.
[CmdletBinding()]
param(
    [string]$ReportPath = (Join-Path $env:TEMP 'opencode\uninstall-leftovers.json')
)

$ErrorActionPreference = 'Stop'

function Test-ProtectedPath([string]$Path) {
    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    $full = [IO.Path]::GetFullPath($Path)
    return $full -like '*\Clash for Windows*' -or $full -like '*\.config\clash*'
}

function Get-PathProbe([string]$Path) {
    if (Test-ProtectedPath $Path) {
        return [pscustomobject]@{ path = $Path; exists = $null; skipped = 'protected' }
    }
    return [pscustomobject]@{ path = $Path; exists = (Test-Path -LiteralPath $Path); skipped = $null }
}

function Get-UninstallKey([string]$AppId) {
    $paths = @(
        "HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\$AppId",
        "HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\$AppId"
    )
    foreach ($p in $paths) {
        if (Test-Path -LiteralPath $p) {
            $item = Get-ItemProperty -LiteralPath $p -ErrorAction SilentlyContinue
            return [pscustomobject]@{
                appId            = $AppId
                key              = $p
                displayName      = $item.DisplayName
                displayVersion   = $item.DisplayVersion
                installLocation  = $item.InstallLocation
            }
        }
    }
    return [pscustomobject]@{ appId = $AppId; key = $null; displayName = $null; displayVersion = $null; installLocation = $null }
}

function Get-RunValue([string]$Name) {
    $key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
    $item = Get-ItemProperty -LiteralPath $key -ErrorAction SilentlyContinue
    if (-not $item) { return $null }
    return $item.$Name
}

$pf = ${env:ProgramFiles}
$pf86 = ${env:ProgramFiles(x86)}
$ad = $env:APPDATA
$lad = $env:LOCALAPPDATA

$installDirs = @(
    (Join-Path $pf 'ModernSparkle'),
    (Join-Path $pf 'ModernSparkle-Classic'),
    (Join-Path $pf 'ModernSparkle-MIUIX'),
    (Join-Path $pf 'ModernSparkle-Native'),
    (Join-Path $pf 'CFW Mihomo Classic'),
    (Join-Path $pf 'CFW Mihomo MIUIX'),
    (Join-Path $pf 'CFW Native'),
    (Join-Path $pf 'ClashModern'),
    (Join-Path $pf 'ClashModern Service'),
    (Join-Path $pf 'CFW Native Service'),
    (Join-Path $pf 'CFW Subconverter')
)
if ($pf86) {
    $installDirs += @(
        (Join-Path $pf86 'ModernSparkle'),
        (Join-Path $pf86 'ModernSparkle-Classic'),
        (Join-Path $pf86 'ModernSparkle-MIUIX'),
        (Join-Path $pf86 'ModernSparkle-Native')
    )
}

$userHomes = @(
    (Join-Path $ad 'CFW Mihomo Classic'),
    (Join-Path $ad 'CFW Mihomo MIUIX'),
    (Join-Path $ad 'CFW Native'),
    (Join-Path $ad 'ClashModern')
)

$services = @('CFWMihomoClassic', 'CFWMihomoMIUIX', 'CFWNativeMihomo', 'CFWModernMihomo') |
    ForEach-Object {
        $svc = Get-Service -Name $_ -ErrorAction SilentlyContinue
        if ($svc) {
            [pscustomobject]@{ name = $_.ToString(); status = [string]$svc.Status; startType = [string]$svc.StartType }
        } else {
            [pscustomobject]@{ name = $_; status = 'absent'; startType = $null }
        }
    }

$report = [ordered]@{
    generatedAt     = (Get-Date).ToString('o')
    mode            = 'dry-run-read-only'
    refused         = @('C:\Program Files\Clash for Windows', '~/.config/clash profile bodies')
    installDirs     = @($installDirs | ForEach-Object { Get-PathProbe $_ })
    userHomes       = @($userHomes | ForEach-Object { Get-PathProbe $_ })
    localAppData    = @(
        (Get-PathProbe (Join-Path $lad 'ClashModern')),
        (Get-PathProbe (Join-Path $lad 'CFW Native'))
    )
    uninstallKeys   = @(
        (Get-UninstallKey 'CFWMihomoClassic'),
        (Get-UninstallKey 'CFWMihomoMIUIX'),
        (Get-UninstallKey 'CFWNative'),
        (Get-UninstallKey 'ClashModern')
    )
    runKeys         = @{
        ClashModern = Get-RunValue 'ClashModern'
        'CFW Native' = Get-RunValue 'CFW Native'
    }
    services        = $services
    nextSteps       = @(
        'Compare this inventory before vs after a VM uninstall (tools/run-install-upgrade-probe.ps1).',
        'Do not sc delete or Remove-Item from this host.',
        'Shared ~/.config/clash catalog is intentionally retained.'
    )
}

$dir = Split-Path -Parent $ReportPath
if (-not (Test-Path -LiteralPath $dir)) {
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
}
($report | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath $ReportPath -Encoding utf8
Write-Host "wrote $ReportPath"
$report | ConvertTo-Json -Depth 6
