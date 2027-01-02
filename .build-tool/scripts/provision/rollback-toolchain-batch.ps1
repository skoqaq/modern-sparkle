#Requires -Version 7.0
<#
.SYNOPSIS
  Dry-run by default: plan junction removal (rmdir) and stash restore for a migrated batch.
.PARAMETER Batch
  Components | Inno | Go | Flutter | Rust | Jdk
.PARAMETER StashPath
  Explicit legacy stash directory for a single-link batch.
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory)]
    [ValidateSet('Components', 'Inno', 'Go', 'Flutter', 'Rust', 'Jdk')]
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
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([string]$LinkPath)
    if (-not (Test-Path -LiteralPath $LinkPath)) {
        Write-Host "[rollback] junction path absent: $LinkPath"
        return $true
    }
    $item = Get-Item -LiteralPath $LinkPath -Force
    if (-not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Not a junction/reparse point (refusing): $LinkPath"
    }
    if ($Execute) {
        if (-not $PSCmdlet.ShouldProcess($LinkPath, 'rmdir junction')) {
            return $false
        }
        cmd.exe /d /s /c "rmdir `"$LinkPath`""
        if ($LASTEXITCODE -ne 0) { throw "rmdir failed for junction $LinkPath" }
    }
    else {
        Write-Host "[dry-run] cmd /c rmdir `"$LinkPath`""
    }
    return $true
}

function Restore-LegacyStash {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([string]$Stash, [string]$RestorePath)
    if (-not (Test-Path -LiteralPath $Stash)) { throw "Stash missing: $Stash" }
    if (Test-Path -LiteralPath $RestorePath) {
        $existing = Get-Item -LiteralPath $RestorePath -Force
        if (-not ($existing.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Restore target already exists and is not a junction: $RestorePath"
        }
        if (-not $Execute) {
            Write-Host "[dry-run] junction will be removed before restore to $RestorePath"
            return $true
        }
    }
    if ($Execute) {
        if (-not $PSCmdlet.ShouldProcess($RestorePath, "Move-Item stash $Stash")) {
            return $false
        }
        $parent = Split-Path -Parent $RestorePath
        New-Item -ItemType Directory -Force -Path $parent | Out-Null
        Move-Item -LiteralPath $Stash -Destination $RestorePath
    }
    else {
        Write-Host "[dry-run] Move-Item -LiteralPath `"$Stash`" -Destination `"$RestorePath`""
    }
    return $true
}

function Update-ManifestRolledBack {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [string]$Root,
        [string[]]$ToolIds
    )
    $manifestPath = Join-Path $Root '.build-tool/manifests/toolchain-manifest.json'
    if (-not $PSCmdlet.ShouldProcess($manifestPath, "clear migratedAt for $($ToolIds -join ', ')")) {
        return
    }
    $idsJson = ConvertTo-Json -InputObject @($ToolIds) -Compress
    $env:PYTHONUTF8 = '1'
    $py = @"
import json, pathlib
p = pathlib.Path(r'$manifestPath')
data = json.loads(p.read_text(encoding='utf-8'))
ids = set(json.loads(r'$idsJson'))
matched = 0
for tool in data.get('tools', []):
    if tool.get('id') in ids:
        tool['migratedAt'] = None
        matched += 1
if matched != len(ids):
    raise SystemExit('tool id not found in manifest')
p.write_text(json.dumps(data, indent=2, ensure_ascii=False) + '\n', encoding='utf-8')
"@
    & python -c $py
    if ($LASTEXITCODE) { throw 'manifest rollback update failed' }
}

$RepoRoot = Get-CfwRepoRootLocal -Start $RepoRoot
$bt = Join-Path $RepoRoot '.build-tool'

$map = @{
    Components = @(
        @{ ToolId = 'components-windows'; Link = 'ClashNative/.build/components/windows'; StashG = 'tmp/legacy/components/windows.legacy-*' }
    )
    Inno       = @(
        @{ ToolId = 'inno'; Link = '.build/inno'; StashG = 'tmp/legacy/inno/inno.legacy-*' }
    )
    Go         = @(
        @{ ToolId = 'go'; Link = 'ClashNative/.build/windows-sdk/go'; StashG = 'tmp/legacy/go/go.legacy-*' }
    )
    Flutter    = @(
        @{ ToolId = 'flutter'; Link = 'ClashNative/.build/windows-toolchain/sdk/flutter'; StashG = 'tmp/legacy/flutter/flutter.legacy-*' }
    )
    Rust       = @(
        @{ ToolId = 'rust'; Link = 'ClashModern/.build/rustup'; StashG = 'tmp/legacy/rust/rustup.legacy-*' },
        @{ ToolId = 'rust'; Link = 'ClashModern/.build/cargo'; StashG = 'tmp/legacy/rust/cargo.legacy-*' },
        @{ ToolId = 'rust'; Link = 'ClashNative/.build/windows-sdk/rustup'; StashG = 'tmp/legacy/rust-native/rustup.legacy-*' },
        @{ ToolId = 'rust'; Link = 'ClashNative/.build/windows-sdk/cargo'; StashG = 'tmp/legacy/rust-native/cargo.legacy-*' }
    )
    Jdk        = @(
        @{ ToolId = 'jdk-zulu-25'; Link = 'ClashModern/.build/jdk/zulu-25'; StashG = $null; LegacyJunctionOnly = $true }
    )
}

$entries = $map[$Batch]
if ($StashPath -and $entries.Count -gt 1) {
    throw "-StashPath cannot be used with multi-link batch $Batch"
}

$plan = @()
foreach ($entry in $entries) {
    $entryStash = $null
    if ($entry.StashG) {
        if ($StashPath) {
            $entryStash = (Resolve-Path -LiteralPath $StashPath).Path
        }
        else {
            $found = Get-Item -Path (Join-Path $bt $entry.StashG) -ErrorAction SilentlyContinue |
                Sort-Object LastWriteTime -Descending |
                Select-Object -First 1
            if ($found) { $entryStash = $found.FullName }
        }
        if (-not $entryStash) {
            throw "No stash found for $($entry.Link) (pass -StashPath for single-link batches)"
        }
    }
    elseif (-not $entry.LegacyJunctionOnly) {
        throw "No rollback plan for $($entry.Link)"
    }
    $plan += @{
        Entry = $entry
        Link  = (Join-Path $RepoRoot ($entry.Link -replace '/', '\'))
        Stash = $entryStash
    }
}

$toolIds = @($entries | ForEach-Object { $_.ToolId } | Select-Object -Unique)
Write-Host "[rollback] Batch=$Batch Execute=$Execute"

$ok = $true
foreach ($item in $plan) {
    if (-not (Remove-DirectoryJunction -LinkPath $item.Link)) {
        $ok = $false
        continue
    }
    if ($item.Stash) {
        if (-not (Restore-LegacyStash -Stash $item.Stash -RestorePath $item.Link)) {
            $ok = $false
        }
    }
    else {
        Write-Host "[rollback] junction-only entry; canonical tree left untouched: $($item.Link)"
    }
}

if ($Execute) {
    if ($ok) {
        Update-ManifestRolledBack -Root $RepoRoot -ToolIds $toolIds
        Write-Host "[rollback] manifest migratedAt cleared for: $($toolIds -join ', ')"
    }
    else {
        Write-Host '[rollback] skipped manifest update because one or more actions were not executed'
    }
}
else {
    Write-Host "[dry-run] manifest: set migratedAt=null for $($toolIds -join ', ')"
}
Write-Host "[rollback] plan complete"
