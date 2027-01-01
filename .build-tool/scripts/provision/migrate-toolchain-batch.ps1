#Requires -Version 7.0
<#
.SYNOPSIS
  Copy a toolchain batch into .build-tool and replace the legacy directory with a junction.
.PARAMETER Batch
  Components | Inno | Go | Flutter
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('Components', 'Inno', 'Go', 'Flutter')]
    [string]$Batch,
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

function Assert-MigratePair {
    param(
        [string]$RepoRoot,
        [string]$BuildToolRoot,
        [string]$Source,
        [string]$Destination
    )
    $srcFull = [IO.Path]::GetFullPath($Source)
    $dstFull = [IO.Path]::GetFullPath($Destination)
    $btFull = [IO.Path]::GetFullPath($BuildToolRoot)
    if (-not $dstFull.StartsWith($btFull, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Destination must be under .build-tool: $dstFull"
    }
    if ($srcFull.StartsWith($btFull, [StringComparison]::OrdinalIgnoreCase) -and -not ($srcFull -match 'legacy')) {
        throw "Source must not be inside canonical .build-tool: $srcFull"
    }
}

function Invoke-CheckedRobocopy {
    param(
        [string]$Source,
        [string]$Destination,
        [string]$BuildToolRoot
    )
    Assert-MigratePair -RepoRoot '' -BuildToolRoot $BuildToolRoot -Source $Source -Destination $Destination

    if (Test-Path -LiteralPath $Source) {
        $srcItem = Get-Item -LiteralPath $Source -Force
        if ($srcItem.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            $target = ($srcItem.Target | Select-Object -First 1)
            if ($target -and ([IO.Path]::GetFullPath($target) -eq [IO.Path]::GetFullPath($Destination))) {
                Write-Host "[migrate] Source already junctioned to destination; skipping robocopy"
                return
            }
        }
    }

    if (Test-Path -LiteralPath $Destination) {
        $dstItem = Get-Item -LiteralPath $Destination -Force
        if ($dstItem.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw "Destination is a reparse point; aborting to avoid mirroring through a junction: $Destination"
        }
        $childCount = @(Get-ChildItem -LiteralPath $Destination -Force -ErrorAction SilentlyContinue).Count
        if ($childCount -gt 0) {
            Write-Host "[migrate] Destination already populated ($childCount entries); using /E incremental only (never /MIR)"
        }
    }

    if ($WhatIf) {
        Write-Host "[whatif] robocopy $Source -> $Destination /E /COPY:DAT"
        return
    }
    New-Item -ItemType Directory -Force -Path $Destination | Out-Null
    # Never use /MIR: avoids deleting unexpected extra files under a populated canonical tree.
    & robocopy $Source $Destination /E /COPY:DAT /R:2 /W:1 /NFL /NDL /NJH /NJS /NC /NS | Out-Null
    if ($LASTEXITCODE -ge 8) {
        throw "robocopy failed ($LASTEXITCODE) $Source -> $Destination"
    }
}

function Remove-DirectoryJunctionOnly {
    param([string]$LinkPath)
    if (-not (Test-Path -LiteralPath $LinkPath)) { return }
    $item = Get-Item -LiteralPath $LinkPath -Force
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
        if ($WhatIf) {
            Write-Host "[whatif] cmd /c rmdir `"$LinkPath`""
            return
        }
        cmd.exe /d /s /c "rmdir `"$LinkPath`""
        if ($LASTEXITCODE -ne 0) { throw "rmdir failed for junction $LinkPath" }
    }
}

function Set-DirectoryJunction {
    param(
        [string]$LinkPath,
        [string]$TargetPath
    )
    $targetFull = (Resolve-Path -LiteralPath $TargetPath).Path
    if ($WhatIf) {
        Write-Host "[whatif] junction $LinkPath -> $targetFull"
        return
    }
    if (Test-Path -LiteralPath $LinkPath) {
        $item = Get-Item -LiteralPath $LinkPath -Force
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            Remove-DirectoryJunctionOnly -LinkPath $LinkPath
        }
        else {
            throw "Refusing to junction over non-reparse directory: $LinkPath (move aside first)"
        }
    }
    $parent = Split-Path -Parent $LinkPath
    if (-not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Force -Path $parent | Out-Null
    }
    cmd.exe /d /s /c "mklink /J `"$LinkPath`" `"$targetFull`"" | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "mklink /J failed for $LinkPath" }
}

function Move-LegacyAside {
    param([string]$Path, [string]$StashRoot, [string]$Tag)
    $name = Split-Path -Leaf $Path
    $stash = Join-Path $StashRoot ("{0}.legacy-{1}" -f $name, $Tag)
    if ($WhatIf) {
        Write-Host "[whatif] Move-Item $Path -> $stash"
        return $stash
    }
    if (Test-Path -LiteralPath $Path) {
        $item = Get-Item -LiteralPath $Path -Force
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            Remove-DirectoryJunctionOnly -LinkPath $Path
        }
        else {
            if (Test-Path -LiteralPath $stash) { throw "Stash already exists: $stash" }
            $stashParent = Split-Path -Parent $stash
            New-Item -ItemType Directory -Force -Path $stashParent | Out-Null
            Move-Item -LiteralPath $Path -Destination $stash
            Write-Host "[migrate] stashed legacy tree at $stash"
        }
    }
    return $stash
}

function Update-ManifestMigratedAt {
    param(
        [string]$RepoRoot,
        [string]$ToolId
    )
    if ($WhatIf) { return }
    $manifestPath = Join-Path $RepoRoot '.build-tool/manifests/toolchain-manifest.json'
    $env:PYTHONUTF8 = '1'
    $py = @"
import datetime, json, pathlib
p = pathlib.Path(r'$manifestPath')
data = json.loads(p.read_text(encoding='utf-8'))
stamp = datetime.datetime.now().astimezone().isoformat(timespec='seconds')
for tool in data.get('tools', []):
    if tool.get('id') == '$ToolId':
        tool['migratedAt'] = stamp
        break
else:
    raise SystemExit('tool id not found in manifest')
p.write_text(json.dumps(data, indent=2, ensure_ascii=False) + '\n', encoding='utf-8')
"@
    & python -c $py
    if ($LASTEXITCODE) { throw "manifest update failed for $ToolId" }
}

$RepoRoot = Get-CfwRepoRootLocal -Start $RepoRoot
$bt = Join-Path $RepoRoot '.build-tool'
$stash = Join-Path $bt 'tmp/legacy'
$tag = Get-Date -Format 'yyyyMMdd-HHmmss'

$batches = @{
    Components = @{
        ToolId = 'components-windows'
        Source = Join-Path $RepoRoot 'ClashNative/.build/components/windows'
        Dest   = Join-Path $bt 'components/windows'
        Stash  = Join-Path $stash 'components'
        PostVerify = { param($r) & (Join-Path $r '.build-tool/scripts/verify-build-tool.ps1') -RepoRoot $r -AllowMissingJdk; if ($LASTEXITCODE -eq 2) { throw 'verify failed after copy' } }
    }
    Inno = @{
        ToolId = 'inno'
        Source = Join-Path $RepoRoot '.build/inno'
        Dest   = Join-Path $bt 'toolchains/inno'
        Stash  = Join-Path $stash 'inno'
        PostVerify = { param($r)
            $iscc = Join-Path $r '.build-tool/toolchains/inno/compiler/ISCC.exe'
            if (-not (Test-Path -LiteralPath $iscc)) { throw "ISCC missing after copy" }
        }
    }
    Go = @{
        ToolId = 'go'
        Source = Join-Path $RepoRoot 'ClashNative/.build/windows-sdk/go'
        Dest   = Join-Path $bt 'toolchains/go'
        Stash  = Join-Path $stash 'go'
        PostVerify = { param($r)
            $go = Join-Path $r '.build-tool/toolchains/go/bin/go.exe'
            if (-not (Test-Path -LiteralPath $go)) { throw 'go.exe missing after copy' }
            & $go version | Out-Host
        }
    }
    Flutter = @{
        ToolId = 'flutter'
        Source = Join-Path $RepoRoot 'ClashNative/.build/windows-toolchain/sdk/flutter'
        Dest   = Join-Path $bt 'toolchains/flutter'
        Stash  = Join-Path $stash 'flutter'
        PostVerify = { param($r)
            $fb = Join-Path $r '.build-tool/toolchains/flutter/bin/flutter.bat'
            if (-not (Test-Path -LiteralPath $fb)) { throw 'flutter.bat missing after copy' }
        }
    }
}

$cfg = $batches[$Batch]
if (-not (Test-Path -LiteralPath $cfg.Source)) { throw "Source missing: $($cfg.Source)" }
Write-Host "[migrate] Batch ${Batch}: $($cfg.Source) -> $($cfg.Dest)"
Invoke-CheckedRobocopy -Source $cfg.Source -Destination $cfg.Dest -BuildToolRoot $bt
if (-not $WhatIf) {
    & $cfg.PostVerify $RepoRoot
}
Move-LegacyAside -Path $cfg.Source -StashRoot $cfg.Stash -Tag $tag | Out-Null
Set-DirectoryJunction -LinkPath $cfg.Source -TargetPath $cfg.Dest
Update-ManifestMigratedAt -RepoRoot $RepoRoot -ToolId $cfg.ToolId
Write-Host "[migrate] Batch $Batch complete"