#Requires -Version 7.0
# Read-only copy of ~/.config/clash into an isolated tree; manifest SHA-256 only (no secrets in git).
param(
    [string]$Source = (Join-Path $env:USERPROFILE '.config\clash'),
    [string]$DestRoot = (Join-Path $env:TEMP 'opencode\cfw-legacy-clone'),
    [string]$ManifestPath = '',
    [switch]$VerifySourceUnchanged
)

$ErrorActionPreference = 'Stop'
$anchor = Join-Path $Source 'profiles\1796993576388.yml'
$expectedAnchor = '8B708E54E9FFCCA60CBEF65E5D5211B53DA67A1D258022A6AEC28FDF6404542D'
if (-not (Test-Path -LiteralPath $Source)) { throw "Source missing: $Source" }
if (-not (Test-Path -LiteralPath $anchor)) { throw "Safety anchor missing: $anchor" }
$anchorHash = (Get-FileHash -LiteralPath $anchor -Algorithm SHA256).Hash
if ($anchorHash -ne $expectedAnchor) { throw "Anchor SHA-256 mismatch; aborting to protect live catalog." }

if ($VerifySourceUnchanged -and (Test-Path -LiteralPath $DestRoot)) {
    $prev = Join-Path $DestRoot 'MANIFEST.sha256.json'
    if (-not (Test-Path $prev)) { throw 'Verify requested but no prior manifest' }
    $old = Get-Content -Raw -LiteralPath $prev | ConvertFrom-Json
    if ($old.anchorSha256 -ne $anchorHash) { throw 'Live anchor changed since provision' }
    Write-Host 'anchor unchanged'
    return
}

if (Test-Path -LiteralPath $DestRoot) { Remove-Item -LiteralPath $DestRoot -Recurse -Force }
New-Item -ItemType Directory -Force -Path $DestRoot | Out-Null

$toCopy = @('profiles', 'cfw-settings.yaml', 'config.yaml', 'list.yml')
$copied = [System.Collections.Generic.List[object]]::new()
foreach ($name in $toCopy) {
    $src = Join-Path $Source $name
    if (-not (Test-Path -LiteralPath $src)) { continue }
    $dst = Join-Path $DestRoot $name
    if ((Get-Item -LiteralPath $src).PSIsContainer) {
        Copy-Item -LiteralPath $src -Destination $dst -Recurse -Force
        Get-ChildItem -LiteralPath $dst -Recurse -File | ForEach-Object {
            $rel = [IO.Path]::GetRelativePath($DestRoot, $_.FullName) -replace '\\', '/'
            $copied.Add([ordered]@{ path = $rel; sha256 = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash; bytes = $_.Length })
        }
    } else {
        Copy-Item -LiteralPath $src -Destination $dst -Force
        $rel = [IO.Path]::GetRelativePath($DestRoot, $dst) -replace '\\', '/'
        $copied.Add([ordered]@{ path = $rel; sha256 = (Get-FileHash -LiteralPath $dst -Algorithm SHA256).Hash; bytes = (Get-Item $dst).Length })
    }
}

$manifest = [ordered]@{
    provisionedAt = (Get-Date).ToString('o')
    sourceRoot = $Source
    destRoot = $DestRoot
    anchorSha256 = $anchorHash
    files = @($copied | Sort-Object path)
}
if (-not $ManifestPath) { $ManifestPath = Join-Path $DestRoot 'MANIFEST.sha256.json' }
$manifest | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $ManifestPath -Encoding utf8
Write-Host "provisioned $($copied.Count) files -> $DestRoot"
Write-Host "manifest: $ManifestPath"