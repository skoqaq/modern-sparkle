#Requires -Version 7.0
# Silent upgrade + legacy DelTree probe under isolated Program Files trees (VM use).
# Seeds a prior install via registry + legacy folder, then runs the new setup silently.
param(
    [Parameter(Mandatory)]
    [ValidateSet('Modern', 'Native', 'Classic')]
    [string]$Product,
    [Parameter(Mandatory)]
    [string]$NewInstaller,
    [string]$LegacyExeName,
    [string]$NewExeName,
    [string]$AppId,
    [string]$LegacyFolder,
    [string]$FreshFolder,
    [string]$ReportPath = (Join-Path $env:TEMP 'opencode\install-upgrade-probe.json')
)

$ErrorActionPreference = 'Stop'
if (-not (Test-Path -LiteralPath $NewInstaller)) { throw "Missing installer: $NewInstaller" }

$pf = ${env:ProgramFiles}
$legacyRoot = Join-Path $pf $LegacyFolder
$freshRoot = Join-Path $pf $FreshFolder
$marker = Join-Path $legacyRoot '.upgrade-probe-legacy'
$uninstallKey = "HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\$AppId"

function Assert-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $p = New-Object Security.Principal.WindowsPrincipal($id)
    if (-not $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Administrator elevation required for Program Files upgrade probe.'
    }
}

$isAdmin = (New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    $argList = @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $PSCommandPath,
        '-Product', $Product,
        '-NewInstaller', $NewInstaller,
        '-ReportPath', $ReportPath,
        '-LegacyFolder', $LegacyFolder,
        '-FreshFolder', $FreshFolder,
        '-AppId', $AppId
    )
    if ($LegacyExeName) { $argList += @('-LegacyExeName', $LegacyExeName) }
    if ($NewExeName) { $argList += @('-NewExeName', $NewExeName) }
    $p = Start-Process -FilePath (Get-Command pwsh).Source -Verb RunAs -ArgumentList $argList -Wait -PassThru
    if ($p.ExitCode -ne 0) { exit $p.ExitCode }
    if (Test-Path -LiteralPath $ReportPath) { Get-Content -Raw -LiteralPath $ReportPath | Write-Host }
    exit 0
}

# Whitelist only the four legacy install folder names from the naming contract.
$allowedLegacy = @('CFW Mihomo Classic', 'CFW Mihomo MIUIX', 'CFW Native', 'ClashModern')
if ($LegacyFolder -notin $allowedLegacy) { throw "Legacy folder not whitelisted: $LegacyFolder" }

foreach ($root in @($legacyRoot, $freshRoot)) {
    if ($root -like '*Clash for Windows*') { throw "Refusing protected path: $root" }
}

if (Test-Path -LiteralPath $freshRoot) {
    Remove-Item -LiteralPath $freshRoot -Recurse -Force
}
if (Test-Path -LiteralPath $legacyRoot) {
    Remove-Item -LiteralPath $legacyRoot -Recurse -Force
}
New-Item -ItemType Directory -Force -Path $legacyRoot | Out-Null
Set-Content -LiteralPath $marker -Value "legacy-$(Get-Date -Format o)" -Encoding utf8
if ($LegacyExeName) {
    Set-Content -LiteralPath (Join-Path $legacyRoot $LegacyExeName) -Value 'stub' -Encoding ascii
}
if (-not (Test-Path -LiteralPath $uninstallKey)) {
    New-Item -Path $uninstallKey | Out-Null
}
Set-ItemProperty -LiteralPath $uninstallKey -Name InstallLocation -Value ($legacyRoot + '\')
Set-ItemProperty -LiteralPath $uninstallKey -Name DisplayVersion -Value '2026.12.000'

$dir = Split-Path -LiteralPath $ReportPath
if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
$innoLog = Join-Path $dir "inno-$Product.log"

$beforeLegacy = Test-Path -LiteralPath $legacyRoot
$beforeMarker = Test-Path -LiteralPath $marker
$proc = Start-Process -FilePath $NewInstaller -ArgumentList @(
    '/VERYSILENT', '/NORESTART', '/SUPPRESSMSGBOXES', "`"/DIR=$freshRoot`"", "`"/LOG=$innoLog`""
) -Wait -PassThru
$afterLegacy = Test-Path -LiteralPath $legacyRoot
$afterMarker = Test-Path -LiteralPath $marker
$afterFresh = Test-Path -LiteralPath $freshRoot
$newExe = if ($NewExeName) { Test-Path -LiteralPath (Join-Path $freshRoot $NewExeName) } else { $null }

$ok = ($proc.ExitCode -eq 0) -and $afterFresh -and (-not $afterLegacy)
if ($NewExeName) { $ok = $ok -and $newExe }
$result = [ordered]@{
    product = $Product
    exitCode = $proc.ExitCode
    legacyRoot = $legacyRoot
    freshRoot = $freshRoot
    beforeLegacy = $beforeLegacy
    beforeMarker = $beforeMarker
    afterLegacy = $afterLegacy
    afterMarker = $afterMarker
    afterFresh = $afterFresh
    newExePresent = $newExe
    delTreeOk = ($beforeLegacy -and $beforeMarker -and -not $afterLegacy)
    ok = $ok
    timestamp = (Get-Date).ToString('o')
}

$dir = Split-Path -LiteralPath $ReportPath
if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
$result | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $ReportPath -Encoding utf8
Write-Host ($result | ConvertTo-Json -Compress)
if (-not $result.ok) { exit 1 }