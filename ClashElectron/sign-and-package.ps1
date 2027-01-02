#Requires -Version 7.0
<#
Signs an unsigned ClashElectron build tree produced by `prepare.ps1 -SkipSign -NoInno`
and compiles the Classic/MIUIX installers. Used by the release workflow's `signing`
job (CFW_SIGN_BACKEND=ssign with CERTUM_EMAIL/CERTUM_OTP, or a local policy cert).

Input layout (unzipped artifact):
  runtime-stage/                          unsigned runtime stage
  branded/ModernSparkle-Classic.exe
  branded/ModernSparkle-MIUIX.exe         branded, unsigned electron binaries
  asar/Classic.asar
  asar/MIUIX.asar
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$InputDir,
    [Parameter(Mandatory)][string]$Version,
    [ValidateSet('x64','arm64')][string]$Arch = 'x64',
    [string]$OutputDir = '',
    [string]$VersionCode = (Get-Date -Format 'yyyyMMdd-HHmmss')
)
$ErrorActionPreference = 'Stop'
[Console]::InputEncoding = [System.Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
$OutputEncoding = [System.Text.UTF8Encoding]::new($false)
if (-not $OutputDir) { $OutputDir = Join-Path (Split-Path -Parent $PSScriptRoot) 'dist\ClashElectron' }
$InputDir = (Resolve-Path -LiteralPath $InputDir).Path
$OutputDir = [IO.Path]::GetFullPath($OutputDir)
New-Item -ItemType Directory -Force -Path $OutputDir | Out-Null
$runtime = Join-Path $InputDir 'runtime-stage'
if (-not (Test-Path -LiteralPath $runtime)) { throw "Missing runtime-stage in $InputDir" }
foreach ($required in @(
    'resources/static/files/win/common/EnableLoopback.exe',
    'resources/static/files/win/common/tun2socks/amd64/tapinstall.exe',
    'resources/static/files/win/common/tun2socks/amd64/OemVista.inf',
    'resources/static/files/win/x64/mihomo.exe',
    'resources/static/files/default/Country.mmdb'
)) {
    $requiredPath = Join-Path $runtime $required
    if (-not (Test-Path -LiteralPath $requiredPath -PathType Leaf)) {
        throw "Missing required runtime asset: $requiredPath"
    }
}

# Remove legacy payloads excluded by installer.iss before signing/policy checks.
foreach ($unused in @(
    'resources/static/files/win/common/sysproxy.exe',
    'resources/static/files/win/common/tun2socks/i386',
    'resources/static/files/win/common/tun2socks/tap-windows-installer.exe'
)) {
    $unusedPath = Join-Path $runtime $unused
    if (Test-Path -LiteralPath $unusedPath) {
        Remove-Item -LiteralPath $unusedPath -Recurse -Force
    }
}

& (Join-Path $PSScriptRoot 'sign-runtime.ps1') -StagePath $runtime

. (Join-Path $PSScriptRoot 'sign-policy.ps1')
$installers = @()
foreach ($edition in 'Classic', 'MIUIX') {
    $branded = Join-Path $InputDir "branded/ModernSparkle-$edition.exe"
    $archive = Join-Path $InputDir "asar/$edition.asar"
    foreach ($file in $branded, $archive) {
        if (-not (Test-Path -LiteralPath $file)) { throw "Missing signing input: $file" }
    }
    if ((Get-AuthenticodeSignature -LiteralPath $branded).Status -eq 'NotSigned') {
        & (Join-Path $PSScriptRoot 'sign.ps1') -File $branded -Description "Clash Electron $edition"
    }
    if (-not (Test-CfwSignatureAllowed (Get-AuthenticodeSignature -LiteralPath $branded))) {
        throw "Branded executable is not signed: $branded"
    }
    $maintenance = Join-Path $runtime 'resources/maintenance/maintenance.ps1'
    & (Join-Path $PSScriptRoot 'build-inno.ps1') -Edition $edition -Arch $Arch -Runtime $runtime -Branded $branded -Archive $archive -Maintenance $maintenance -OutputPath $OutputDir -Version $Version -VersionCode $VersionCode
    if ($LASTEXITCODE) { throw "build-inno.ps1 failed for $edition ($LASTEXITCODE)" }
    $installer = Join-Path $OutputDir "ModernSparkle-$edition-$Version-windows-$Arch-setup.exe"
    if (-not (Test-Path -LiteralPath $installer)) { throw "Installer missing: $installer" }
    if (-not (Test-CfwSignatureAllowed (Get-AuthenticodeSignature -LiteralPath $installer))) {
        throw "Installer signature is not approved: $installer"
    }
    $installers += $installer
}
$lines256 = @()
$lines512 = @()
foreach ($file in $installers | Sort-Object) {
    $hash256 = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLowerInvariant()
    $hash512 = (Get-FileHash -LiteralPath $file -Algorithm SHA512).Hash.ToLowerInvariant()
    $name = Split-Path -Leaf $file
    Set-Content -LiteralPath "$file.sha256" -Value "$hash256  $name" -Encoding ascii
    Set-Content -LiteralPath "$file.sha512" -Value "$hash512  $name" -Encoding ascii
    $lines256 += "$hash256  $name"
    $lines512 += "$hash512  $name"
}
Set-Content -LiteralPath (Join-Path $OutputDir 'SHA256SUMS.txt') -Value ($lines256 -join "`n") -Encoding ascii
Set-Content -LiteralPath (Join-Path $OutputDir 'SHA512SUMS.txt') -Value ($lines512 -join "`n") -Encoding ascii
$lines256
