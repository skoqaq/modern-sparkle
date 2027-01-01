#Requires -Version 7.0
<#
.SYNOPSIS
  Dry-run by default: plan junction removal (rmdir) and stash restore for a migrated batch.
.PARAMETER Batch
  Components | Inno | Go | Flutter
.PARAMETER StashPath
  Explicit legacy stash directory (…/windows.legacy-* or …/inno.legacy-*).
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory)]
    [ValidateSet('Components', 'Inno', 'Go', 'Flutter')]
    [string]$Batch,
    [string]$RepoRoot = '',
    [string]$StashPath = '',
    [switch]$Execute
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

function Remove-DirectoryJunction {
    param([string]$LinkPath)
    if (-not (Test-Path -LiteralPath $LinkPath)) {
        Write-Host "[rollback] junction path absent: $LinkPath"
        return
    }
    $item = Get-Item -LiteralPath $LinkPath -Force
    if (-not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Not a junction/reparse point (refusing): $LinkPath"
    }
    if ($Execute) {
        if ($PSCmdlet.ShouldProcess($LinkPath, 'rmdir junction')) {
            cmd.exe /d /s /c "rmdir `"$LinkPath`""
            if ($LASTEXITCODE -ne 0) { throw "rmdir failed for junction $LinkPath" }
        }
    }
    else {
        Write-Host "[dry-run] cmd /c rmdir `"$LinkPath`""
    }
}

function Restore-LegacyStash {
    param([string]$Stash, [string]$RestorePath)
    if (-not (Test-Path -LiteralPath $Stash)) { throw "Stash missing: $Stash" }
    if (Test-Path -LiteralPath $RestorePath) {
        $existing = Get-Item -LiteralPath $RestorePath -Force
        if (-not ($existing.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Restore target already exists and is not a junction: $RestorePath"
        }
        if (-not $Execute) {
            Write-Host "[dry-run] junction will be removed before restore to $RestorePath"
            return
        }
    }
    if ($Execute) {
        if ($PSCmdlet.ShouldProcess($RestorePath, "Move-Item stash $Stash")) {
            $parent = Split-Path -Parent $RestorePath
            New-Item -ItemType Directory -Force -Path $parent | Out-Null
            Move-Item -LiteralPath $Stash -Destination $RestorePath
        }
    }
    else {
        Write-Host "[dry-run] Move-Item -LiteralPath `"$Stash`" -Destination `"$RestorePath`""
    }
}

$RepoRoot = Get-CfwRepoRootLocal -Start $RepoRoot
$bt = Join-Path $RepoRoot '.build-tool'

$map = @{
    Components = @{
        Link   = Join-Path $RepoRoot 'ClashNative/.build/components/windows'
        StashG = Join-Path $bt 'tmp/legacy/components/windows.legacy-*'
    }
    Inno       = @{
        Link   = Join-Path $RepoRoot '.build/inno'
        StashG = Join-Path $bt 'tmp/legacy/inno/inno.legacy-*'
    }
    Go         = @{
        Link   = Join-Path $RepoRoot 'ClashNative/.build/windows-sdk/go'
        StashG = Join-Path $bt 'tmp/legacy/go/go.legacy-*'
    }
    Flutter    = @{
        Link   = Join-Path $RepoRoot 'ClashNative/.build/windows-toolchain/sdk/flutter'
        StashG = Join-Path $bt 'tmp/legacy/flutter/flutter.legacy-*'
    }
}

$entry = $map[$Batch]
if (-not $StashPath) {
    $found = Get-Item -Path $entry.StashG -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if ($found) { $StashPath = $found.FullName }
}
if (-not $StashPath) { throw "No stash found for $Batch (pass -StashPath)" }

Write-Host "[rollback] Batch=$Batch Execute=$Execute"
Remove-DirectoryJunction -LinkPath $entry.Link
Restore-LegacyStash -Stash $StashPath -RestorePath $entry.Link
Write-Host "[rollback] plan complete"