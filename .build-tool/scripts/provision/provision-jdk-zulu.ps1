#Requires -Version 7.0
[CmdletBinding()]
param(
    [string]$RepoRoot = '',
    [switch]$WhatIf
)

$ErrorActionPreference = 'Stop'

function Get-CfwRepoRootLocal {
    param([string]$Start)
    if ($Start) { return (Resolve-Path -LiteralPath $Start).Path }
    $cursor = $PSScriptRoot
    for ($i = 0; $i -lt 10; $i++) {
        $cursor = Split-Path -Parent $cursor
        if (Test-Path -LiteralPath (Join-Path $cursor '.git')) {
            return (Resolve-Path -LiteralPath $cursor).Path
        }
    }
    throw 'Repo root not found'
}

$RepoRoot = Get-CfwRepoRootLocal -Start $RepoRoot
$manifestPath = Join-Path $RepoRoot '.build-tool/manifests/toolchain-manifest.json'
$manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
$jdkTool = $manifest.tools | Where-Object { $_.id -eq 'jdk-zulu-25' } | Select-Object -First 1
if (-not $jdkTool) { throw 'manifest missing tools jdk-zulu-25' }

$destHome = Join-Path $RepoRoot ($jdkTool.installPath -replace '/', '\')
$javaMarker = Join-Path $destHome 'bin/java.exe'

function Initialize-JdkLegacyJunction {
    foreach ($legacyRel in @($jdkTool.legacyJunctionPaths)) {
        if (-not $legacyRel) { continue }
        $link = Join-Path $RepoRoot ($legacyRel -replace '/', '\')
        $expected = (Resolve-Path -LiteralPath $destHome).Path
        if (Test-Path -LiteralPath $link) {
            $item = Get-Item -LiteralPath $link -Force
            if (-not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                throw "Legacy JDK path exists and is not a junction: $link"
            }
            $target = ($item.Target | Select-Object -First 1)
            if (-not $target -or ([IO.Path]::GetFullPath($target).TrimEnd('\') -ne $expected.TrimEnd('\'))) {
                throw "Legacy JDK junction points elsewhere: $link -> $target"
            }
            Write-Host "[provision-jdk] Reusing junction $link -> $expected"
            continue
        }
        $parent = Split-Path -Parent $link
        New-Item -ItemType Directory -Force -Path $parent | Out-Null
        cmd.exe /d /s /c "mklink /J `"$link`" `"$expected`"" | Out-Null
        if ($LASTEXITCODE -ne 0) {
            throw "Failed to create JDK legacy junction: $link -> $expected"
        }
        Write-Host "[provision-jdk] Created junction $link -> $expected"
    }
}

if (Test-Path -LiteralPath $javaMarker) {
    Write-Host "[provision-jdk] Reusing $destHome"
    Initialize-JdkLegacyJunction
    exit 0
}

$dl = $jdkTool.download
$url = $dl.url
$zipName = $dl.archiveName
$downloads = Join-Path $RepoRoot '.build-tool/tmp/downloads'
$zipPath = Join-Path $downloads $zipName
New-Item -ItemType Directory -Force -Path $downloads, (Split-Path -Parent $destHome) | Out-Null

if ($WhatIf) {
    Write-Host "[whatif] curl $url -> $zipPath; expand; install -> $destHome"
    exit 0
}

$needs = -not (Test-Path -LiteralPath $zipPath)
if (-not $needs -and $dl.sha256) {
    $cached = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($cached -ne $dl.sha256.ToLowerInvariant()) { $needs = $true }
}
if ($needs) {
    Write-Host "[provision-jdk] Downloading $url"
    & curl.exe -fSL --retry 3 -o $zipPath $url
    if ($LASTEXITCODE) { throw "curl failed ($LASTEXITCODE)" }
}

$hash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
if ($dl.sha256) {
    if ($hash -ne $dl.sha256.ToLowerInvariant()) { throw "ZIP SHA-256 mismatch ($hash)" }
}
else {
    Write-Host "[provision-jdk] ZIP SHA-256 (pin in manifest): $hash"
}

$stage = Join-Path $downloads 'zulu-extract'
if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
New-Item -ItemType Directory -Force -Path $stage | Out-Null
Expand-Archive -LiteralPath $zipPath -DestinationPath $stage
$inner = Get-ChildItem -LiteralPath $stage -Directory | Select-Object -First 1
if (-not $inner) { throw 'empty zip extract' }
if (Test-Path -LiteralPath $destHome) {
    $d = Get-Item -LiteralPath $destHome -Force
    if ($d.Attributes -band [IO.FileAttributes]::ReparsePoint) {
        cmd.exe /d /s /c "rmdir `"$destHome`""
    }
    else {
        throw "destHome exists and is not a junction: $destHome"
    }
}
Move-Item -LiteralPath $inner.FullName -Destination $destHome
Initialize-JdkLegacyJunction
Write-Host "[provision-jdk] Installed JAVA_HOME=$destHome"
& (Join-Path $destHome 'bin/java.exe') -version