#Requires -Version 7.0
<#
Downloads and verifies the pinned MetaCubeX/subconverter release archives, then
extracts them for ClashElectron/package-subconverter.ps1.
#>
[CmdletBinding()]
param(
    [switch]$Force
)
$ErrorActionPreference = 'Stop'
[Console]::InputEncoding = [System.Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
$OutputEncoding = [System.Text.UTF8Encoding]::new($false)

$root = Split-Path -Parent $PSScriptRoot
$baseDir = Join-Path $root '.build/subconverter'
$tarExe = Join-Path ([Environment]::GetFolderPath('Windows')) 'System32/tar.exe'
if (-not (Test-Path -LiteralPath $tarExe)) { throw "System tar.exe not found: $tarExe" }

$archives = @(
    @{
        Name = 'subconverter_win64.7z'
        Url = 'https://github.com/MetaCubeX/subconverter/releases/download/v0.9.2/subconverter_win64.7z'
        Sha = 'aa5441684987d1c7376d5a59a06eda0283de57b1e7cdc2a460f0cf110aeb3ff7'
        ExtractDir = Join-Path $baseDir 'extract-win'
        Binary = Join-Path $baseDir 'extract-win/subconverter/subconverter.exe'
    },
    @{
        Name = 'subconverter_linux64.tar.gz'
        Url = 'https://github.com/MetaCubeX/subconverter/releases/download/v0.9.2/subconverter_linux64.tar.gz'
        Sha = '6ace02b94576626440c79a7954705dcfccb06c5cdf37a33ce8e7d1a0e7d673c6'
        ExtractDir = Join-Path $baseDir 'extract-lin'
        Binary = Join-Path $baseDir 'extract-lin/subconverter/subconverter'
    }
)

New-Item -ItemType Directory -Force -Path $baseDir | Out-Null
foreach ($item in $archives) {
    $archive = Join-Path $baseDir $item.Name
    $needsDownload = $Force -or -not (Test-Path -LiteralPath $archive)
    if (-not $needsDownload) {
        $actual = (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($actual -ne $item.Sha) {
            Write-Warning "Cached $($item.Name) has wrong SHA-256, re-downloading."
            $needsDownload = $true
        }
    }
    if ($needsDownload) {
        Remove-Item -Force -LiteralPath $archive -ErrorAction SilentlyContinue
        & curl.exe -fLsS --retry 3 -o $archive $item.Url
        if ($LASTEXITCODE) { throw "Failed to download $($item.Name) ($LASTEXITCODE)." }
    }
    $actual = (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actual -ne $item.Sha) {
        Remove-Item -Force -LiteralPath $archive -ErrorAction SilentlyContinue
        throw "$($item.Name) SHA-256 mismatch: $actual"
    }
    # Always re-extract from the SHA-256 verified archive into a fresh staging
    # directory and replace the cached tree, so a tampered extract directory can
    # never be signed or packaged from cache.
    $freshExtract = "$($item.ExtractDir)-fresh"
    if (Test-Path -LiteralPath $freshExtract) {
        Remove-Item -Recurse -Force -LiteralPath $freshExtract
    }
    New-Item -ItemType Directory -Force -Path $freshExtract | Out-Null
    $relBinary = $item.Binary.Substring($item.ExtractDir.Length).TrimStart('\', '/')
    $freshBinary = Join-Path $freshExtract $relBinary
    if ($item.Name.EndsWith('.7z')) {
        $sevenZip = @(
            (Join-Path $env:ProgramFiles '7-Zip/7z.exe'),
            (Join-Path ${env:ProgramFiles(x86)} '7-Zip/7z.exe')
        ) | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
        if ($sevenZip) {
            & $sevenZip x -y "-o$freshExtract" $archive | Out-Null
            if ($LASTEXITCODE) { throw "Failed to extract $($item.Name) ($LASTEXITCODE)." }
        } else {
            & $tarExe -xf $archive -C $freshExtract
            if ($LASTEXITCODE -and -not (Test-Path -LiteralPath $freshBinary -PathType Leaf)) {
                throw "Failed to extract $($item.Name) ($LASTEXITCODE)."
            }
        }
    } else {
        & $tarExe -xzf $archive -C $freshExtract
        if ($LASTEXITCODE) { throw "Failed to extract $($item.Name) ($LASTEXITCODE)." }
    }
    if (-not (Test-Path -LiteralPath $freshBinary -PathType Leaf)) {
        throw "Extracted subconverter binary missing: $freshBinary"
    }
    if (Test-Path -LiteralPath $item.ExtractDir) {
        Remove-Item -Recurse -Force -LiteralPath $item.ExtractDir
    }
    Move-Item -LiteralPath $freshExtract -Destination $item.ExtractDir -Force
    if (-not (Test-Path -LiteralPath $item.Binary -PathType Leaf)) {
        throw "Extracted subconverter binary missing: $($item.Binary)"
    }
}

Write-Host 'Subconverter v0.9.2 archives verified and extracted.'
