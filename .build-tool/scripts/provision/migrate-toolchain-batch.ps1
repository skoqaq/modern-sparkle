#Requires -Version 7.0
<#
.SYNOPSIS
  Copy a toolchain batch into .build-tool and replace the legacy directory with a junction.
.PARAMETER Batch
  Components | Inno | Go | Flutter | Rust | Msvc | Android
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('Components', 'Inno', 'Go', 'Flutter', 'Rust', 'Msvc', 'Android')] # Msvc/Android blocked by policy until explicit approval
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

function Invoke-MigrateRustBatch {
    param([string]$Root, [string]$BuildToolRoot, [string]$StashRoot, [string]$Tag)
    $modernRustup = Join-Path $Root 'ClashModern/.build/rustup'
    $modernCargo = Join-Path $Root 'ClashModern/.build/cargo'
    $nativeRustup = Join-Path $Root 'ClashNative/.build/windows-sdk/rustup'
    $nativeCargo = Join-Path $Root 'ClashNative/.build/windows-sdk/cargo'
    $dstRustup = Join-Path $BuildToolRoot 'toolchains/rust/rustup'
    $dstCargo = Join-Path $BuildToolRoot 'toolchains/rust/cargo'
    if (-not (Test-Path -LiteralPath $modernRustup)) { throw "Authoritative rustup missing: $modernRustup" }
    if (-not (Test-Path -LiteralPath $modernCargo)) { throw "Authoritative cargo missing: $modernCargo" }
    Write-Host "[migrate] Batch Rust (authoritative Modern -> canonical)"
    Invoke-CheckedRobocopy -Source $modernRustup -Destination $dstRustup -BuildToolRoot $BuildToolRoot
    Invoke-CheckedRobocopy -Source $modernCargo -Destination $dstCargo -BuildToolRoot $BuildToolRoot
    if (-not $WhatIf) {
        & (Join-Path $Root '.build-tool/scripts/verify-build-tool.ps1') -RepoRoot $Root
        if ($LASTEXITCODE -ge 2) { throw 'verify failed after rust copy; batch BLOCKED' }
    }
    $linkPlan = @(
        @{ Path = $modernRustup; Dest = $dstRustup; Stash = Join-Path $StashRoot 'rust' },
        @{ Path = $modernCargo; Dest = $dstCargo; Stash = Join-Path $StashRoot 'rust' },
        @{ Path = $nativeRustup; Dest = $dstRustup; Stash = Join-Path $StashRoot 'rust-native' },
        @{ Path = $nativeCargo; Dest = $dstCargo; Stash = Join-Path $StashRoot 'rust-native' }
    )
    foreach ($entry in $linkPlan) {
        if (-not (Test-Path -LiteralPath $entry.Path)) {
            Write-Host "[migrate] skip missing legacy path: $($entry.Path)"
            continue
        }
        $item = Get-Item -LiteralPath $entry.Path -Force
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            $tgt = ($item.Target | Select-Object -First 1)
            if ($tgt -and ([IO.Path]::GetFullPath($tgt) -eq [IO.Path]::GetFullPath($entry.Dest))) {
                Write-Host "[migrate] already junctioned: $($entry.Path)"
                continue
            }
        }
        Move-LegacyAside -Path $entry.Path -StashRoot $entry.Stash -Tag $Tag | Out-Null
        Set-DirectoryJunction -LinkPath $entry.Path -TargetPath $entry.Dest
    }
    Update-ManifestMigratedAt -RepoRoot $Root -ToolId 'rust'
}

function Invoke-MigrateSingleBatch {
    param($Cfg, [string]$Root, [string]$BuildToolRoot)
    if (-not (Test-Path -LiteralPath $Cfg.Source)) { throw "Source missing: $($Cfg.Source)" }
    Write-Host "[migrate] Batch ${Batch}: $($Cfg.Source) -> $($Cfg.Dest)"
    Invoke-CheckedRobocopy -Source $Cfg.Source -Destination $Cfg.Dest -BuildToolRoot $BuildToolRoot
    if (-not $WhatIf) {
        & $Cfg.PostVerify $Root
    }
    Move-LegacyAside -Path $Cfg.Source -StashRoot $Cfg.Stash -Tag $tag | Out-Null
    Set-DirectoryJunction -LinkPath $Cfg.Source -TargetPath $Cfg.Dest
    Update-ManifestMigratedAt -RepoRoot $Root -ToolId $Cfg.ToolId
}

switch ($Batch) {
    'Rust' {
        Invoke-MigrateRustBatch -Root $RepoRoot -BuildToolRoot $bt -StashRoot $stash -Tag $tag
    }
    'Msvc' {
        Write-Host @"
[migrate] BLOCKED (exit 41): Batch Msvc is suspended.
- Keep C: Program Files / VS Build Tools and repo legacy ClashNative/.build/msvc unchanged.
- Do not copy MSVC into .build-tool without a file-lock-free window and explicit approval.
- See .build-tool/manifests/TOOLCHAIN-POLICY.md and toolchain-manifest.json (tools.msvc status=deferred).
"@ -ForegroundColor Yellow
        exit 41
        $msvcCfg = @{
            ToolId = 'msvc'
            Source = Join-Path $RepoRoot 'ClashNative/.build/msvc'
            Dest   = Join-Path $bt 'toolchains/msvc'
            Stash  = Join-Path $stash 'msvc'
            PostVerify = { param($r)
                $vc = Join-Path $r '.build-tool/toolchains/msvc/VC/Auxiliary/Build/vcvars64.bat'
                if (-not (Test-Path -LiteralPath $vc)) { throw "vcvars64.bat missing after msvc copy" }
            }
        }
        Invoke-MigrateSingleBatch -Cfg $msvcCfg -Root $RepoRoot -BuildToolRoot $bt
    }
    'Android' {
        Write-Host @"
[migrate] BLOCKED (exit 41): Batch Android is suspended.
- Do not move or repoint C: %LOCALAPPDATA% Android SDK / emulator installs.
- Local builds use repo ClashModern/.build/android-sdk via resolve-build-tool (legacy-first).
- Junction migration to .build-tool requires explicit approval (see TOOLCHAIN-POLICY.md).
"@ -ForegroundColor Yellow
        exit 41
        $andCfg = @{
            ToolId = 'android-sdk'
            Source = Join-Path $RepoRoot 'ClashModern/.build/android-sdk'
            Dest   = Join-Path $bt 'toolchains/android-sdk'
            Stash  = Join-Path $stash 'android-sdk'
            PostVerify = { param($r)
                & (Join-Path $r '.build-tool/scripts/verify-build-tool.ps1') -RepoRoot $r
                if ($LASTEXITCODE -ge 2) { throw 'verify failed after android-sdk copy' }
            }
        }
        Invoke-MigrateSingleBatch -Cfg $andCfg -Root $RepoRoot -BuildToolRoot $bt
    }
    default {
        Invoke-MigrateSingleBatch -Cfg $batches[$Batch] -Root $RepoRoot -BuildToolRoot $bt
    }
}

Write-Host "[migrate] Batch $Batch complete"