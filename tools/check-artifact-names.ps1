#Requires -Version 7.0
# Warn (default) or fail (-Strict) on dist/ filenames that are not in the
# ModernSparkle / CFW.Subconverter allowlist. Empty dist/ only runs self-checks.
[CmdletBinding()]
param([switch]$Strict)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$release = [regex]::new(
    '^(ModernSparkle(-Classic|-MIUIX|-Native)?-\d{4}\.\d{2}(\.\d{3})?-(windows|linux|android|macos)-(x64|arm64|amd64|x86_64|aarch64|arm64-v8a|armeabi-v7a|universal)(-(setup|portable|experimental|unsigned))?(\.(exe|zip|apk|aab|deb|AppImage|tar\.gz)|)|CFW\.Subconverter\.\d{4}\.\d{2}(\.\d{3})?\.(windows-x64\.zip|linux-amd64\.tar\.gz))(\.sha256|\.sha512)?$',
    'CultureInvariant'
)
function Test-CfwArtifactName([string]$Name) {
    if ($Name -eq 'SHA256SUMS.txt' -or $Name -eq 'SHA512SUMS.txt') { return $true }
    if ($Name -eq 'CFW.Mihomo.MIUIX.Setup.2026.12.003.x64.exe') { return $true }
    return $release.IsMatch($Name)
}
$samples = @{
    'ModernSparkle-Classic-2027.01.003-windows-x64-setup.exe' = $true
    'ModernSparkle-2027.01.003-windows-x64-portable.zip' = $true
    'ModernSparkle-2027.01.003-linux-amd64.deb' = $true
    'ModernSparkle-2027.01.003-linux-x86_64.AppImage' = $true
    'ModernSparkle-2027.01.003-android-universal.apk' = $true
    'ModernSparkle-2027.01.003-android-arm64-v8a.apk' = $true
    'ModernSparkle-2027.01.003-windows-arm64-portable.zip' = $true
    'ModernSparkle-2027.01.003-linux-arm64.deb' = $true
    'ModernSparkle-2027.01.003-linux-arm64-portable.tar.gz' = $true
    'ModernSparkle-2027.01.003-macos-arm64-experimental.tar.gz' = $true
    'ClashModern.windows-arm64-portable.zip' = $false
    'CFW.Subconverter.2027.01.003.windows-x64.zip' = $true
    'CFW.Subconverter.2027.01.003.windows-x64.zip.sha256' = $true
    'CFW.Subconverter.2027.01.003.windows-x64.zip.sha512' = $true
    'CFW.Mihomo.MIUIX.Setup.2026.12.003.x64.exe' = $true
    'CFW.Mihomo.MIUIX.Setup.2027.01.001.x64.exe' = $false
    'SHA256SUMS.txt' = $true
    'SHA512SUMS.txt' = $true
    'ClashModern.Setup.2027.01.003.windows-x64.exe' = $false
    'file with space.exe' = $false
    'latest.exe' = $false
}
foreach ($name in $samples.Keys) {
    $ok = Test-CfwArtifactName $name
    if ($ok -ne $samples[$name]) { throw "self-check failed for $name (got $ok)" }
}
$dist = Join-Path $root 'dist'
$bad = @()
if (Test-Path -LiteralPath $dist) {
    Get-ChildItem -LiteralPath $dist -Recurse -File | ForEach-Object {
        if ($_.Name -notmatch '^[A-Za-z0-9._-]+$') { $bad += $_.FullName; return }
        if ($_.Name -match 'latest') { $bad += $_.FullName; return }
        if (-not (Test-CfwArtifactName $_.Name)) { $bad += $_.FullName }
    }
}
if ($bad.Count) {
    $bad | ForEach-Object { Write-Host "unregistered artifact name: $_" }
    if ($Strict) { throw "$($bad.Count) unregistered dist filenames" }
    Write-Warning "$($bad.Count) unregistered dist filenames (warn-only)"
    exit 0
}
Write-Host 'artifact names: ok'
