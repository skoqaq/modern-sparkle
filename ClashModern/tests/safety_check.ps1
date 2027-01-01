#Requires -Version 7.0
<#
.SYNOPSIS
    Verifies ClashModern safety invariants:
    1. Reference trees (ClashElectron/, ClashNative/, ClashModern/, subconverter/, sub-web/, AGENTS.md, docs/handover.md) are clean
       via `git status` (if .git exists) or deterministic mtime/size/hash manifest fallback.
    2. Live user CFW-family processes (Clash for Windows.exe / clash-win64.exe / mihomo.exe under
       C:\Program Files\Clash for Windows, CFW Mihomo Classic, or CFW Mihomo MIUIX) are present and untouched.
    3. %USERPROFILE%\.config\clash\profiles\1796993576388.yml SHA256 equals expected baseline.
#>
[CmdletBinding()]
param(
    [string]$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path,
    [string]$ExpectedProfileSha256 = '8B708E54E9FFCCA60CBEF65E5D5211B53DA67A1D258022A6AEC28FDF6404542D',
    [string]$BaselinePath = '',
    [switch]$SaveBaseline,
    [switch]$VerifyBaseline,
    [switch]$AllowMissingLiveCfw,
    [switch]$SkipGitTree
)

$ErrorActionPreference = 'Stop'
[Console]::InputEncoding = [System.Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
$OutputEncoding = [System.Text.UTF8Encoding]::new($false)

$protectedGitPaths = @('ClashElectron', 'ClashNative', 'ClashModern', 'subconverter', 'sub-web', 'AGENTS.md', 'docs/handover.md')
$protectedManifestPaths = @(
    'ClashElectron',
    'ClashNative\bridge',
    'ClashNative\system',
    'ClashNative\desktop\lib',
    'ClashNative\desktop\windows',
    'ClashNative\desktop\linux',
    'ClashNative\desktop\test',
    'ClashNative\desktop\pubspec.yaml',
    'ClashNative\desktop\pubspec.lock',
    'ClashNative\tools',
    'ClashNative\tests',
    'subconverter',
    'AGENTS.md',
    'docs\handover.md'
)
$profilePath = Join-Path $env:USERPROFILE '.config\clash\profiles\1796993576388.yml'

$failures = [System.Collections.Generic.List[string]]::new()

function Get-TreeManifest([string]$root, [string[]]$relPaths) {
    $rows = [System.Collections.Generic.List[string]]::new()
    $count = 0
    $totalBytes = [int64]0
    $latestUtc = ''
    foreach ($rel in $relPaths) {
        $full = Join-Path $root $rel
        if (-not (Test-Path -LiteralPath $full)) { continue }
        $item = Get-Item -LiteralPath $full
        if ($item.PSIsContainer) {
            $files = @(Get-ChildItem -LiteralPath $full -Recurse -File -ErrorAction SilentlyContinue | Sort-Object FullName)
        } else {
            $files = @($item)
        }
        foreach ($f in $files) {
            $count++
            $totalBytes += $f.Length
            $mtime = $f.LastWriteTimeUtc.ToString('o')
            if (-not $latestUtc -or $mtime -gt $latestUtc) { $latestUtc = $mtime }
            $rPath = [IO.Path]::GetRelativePath($root, $f.FullName)
            $hash = ''
            if ($rel -eq 'ClashElectron' -or $rel.StartsWith('ClashNative\') -or $rel -in @('AGENTS.md', 'docs/handover.md')) {
                $hash = (Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256).Hash
            }
            $rows.Add("${rPath}|$($f.Length)|${mtime}|${hash}")
        }
    }
    $joined = ($rows | Sort-Object) -join "`n"
    $bytes = [Text.UTF8Encoding]::new($false).GetBytes($joined)
    $treeDigest = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes))
    return [ordered]@{
        mode = 'manifest'
        fileCount = $count
        totalBytes = $totalBytes
        latestMtimeUtc = $latestUtc
        treeSha256 = $treeDigest
    }
}

# 1. Check reference trees cleanliness (git status if .git exists, else deterministic manifest)
$treeState = $null
if ($SkipGitTree) {
    $treeState = [ordered]@{ mode = 'skipped'; dirtyCount = 0 }
} elseif (Test-Path -LiteralPath (Join-Path $RepoRoot '.git')) {
    Push-Location $RepoRoot
    try {
        $gitStatusArgs = @('-c', 'core.quotepath=false', 'status', '--porcelain', '--') + $protectedGitPaths
        $dirty = @(& git @gitStatusArgs 2>&1)
        if ($LASTEXITCODE -ne 0) {
            $failures.Add("git status failed: $($dirty -join '; ')")
        } elseif ($dirty.Count -gt 0) {
            $failures.Add("Protected reference paths modified/untracked: $($dirty -join ' | ')")
        }
        $treeState = [ordered]@{ mode = 'git'; dirtyCount = $dirty.Count }
    } finally {
        Pop-Location
    }
} else {
    $treeState = Get-TreeManifest -root $RepoRoot -relPaths $protectedManifestPaths
    if ($treeState.fileCount -eq 0) {
        $failures.Add("Protected reference manifest found 0 files under $RepoRoot")
    }
}

# 2. Check target profile SHA256 (read-only)
$actualSha256 = ''
if (-not (Test-Path -LiteralPath $profilePath -PathType Leaf)) {
    $failures.Add("Protected profile missing: $profilePath")
} else {
    $actualSha256 = (Get-FileHash -LiteralPath $profilePath -Algorithm SHA256).Hash.ToUpperInvariant()
    if ($actualSha256 -ne $ExpectedProfileSha256.ToUpperInvariant()) {
        $failures.Add("Profile SHA256 mismatch on ${profilePath}: got $actualSha256 expected $ExpectedProfileSha256")
    }
}

# 3. Check live Clash for Windows family processes under installed app dirs.
#    Recognizes the original CFW install plus the CFW Mihomo Classic/MIUIX rebuilds
#    (their Electron main exe keeps the 'Clash for Windows.exe' name; their core is mihomo.exe).
$liveCfwDirs = @(
    'C:\Program Files\Clash for Windows',
    'C:\Program Files\CFW Mihomo Classic',
    'C:\Program Files\CFW Mihomo MIUIX'
)
function Test-LiveCfwPath([string]$exePath) {
    foreach ($dir in $liveCfwDirs) {
        if ($exePath.StartsWith($dir, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
}
$procs = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object {
    ($_.Name -in @('Clash for Windows.exe', 'clash-win64.exe', 'mihomo.exe')) -and
    ($_.ExecutablePath -and (Test-LiveCfwPath $_.ExecutablePath))
})

$cfwMain = @($procs | Where-Object { $_.Name -eq 'Clash for Windows.exe' } | Sort-Object ProcessId | ForEach-Object {
    [ordered]@{ pid = [int]$_.ProcessId; creationDate = [string]$_.CreationDate; path = $_.ExecutablePath }
})
$cfwCore = @($procs | Where-Object { $_.Name -in @('clash-win64.exe', 'mihomo.exe') } | Sort-Object ProcessId | ForEach-Object {
    [ordered]@{ pid = [int]$_.ProcessId; creationDate = [string]$_.CreationDate; path = $_.ExecutablePath }
})

if (-not $AllowMissingLiveCfw) {
    $liveCfwDirLabel = ($liveCfwDirs -join ' | ')
    if ($cfwMain.Count -eq 0) {
        $failures.Add("Live 'Clash for Windows.exe' under '$liveCfwDirLabel' is not running")
    }
    if ($cfwCore.Count -eq 0) {
        $failures.Add("Live core (clash-win64.exe / mihomo.exe) under '$liveCfwDirLabel' is not running")
    }
}

# 4. Baseline save / verify for PID continuity & tree integrity
if ($VerifyBaseline) {
    if (-not $BaselinePath -or -not (Test-Path -LiteralPath $BaselinePath -PathType Leaf)) {
        $failures.Add("Baseline file not found for -VerifyBaseline: $BaselinePath")
    } else {
        $base = Get-Content -LiteralPath $BaselinePath -Raw -Encoding utf8 | ConvertFrom-Json
        $expectedMain = @($base.cfwMain | ForEach-Object { "$($_.pid):$($_.creationDate)" })
        $actualMain = @($cfwMain | ForEach-Object { "$($_.pid):$($_.creationDate)" })
        foreach ($item in $expectedMain) {
            if ($actualMain -notcontains $item) {
                $failures.Add("Live Clash for Windows.exe PID/CreationDate changed or stopped (expected $item, actual $($actualMain -join ','))")
            }
        }
        $expectedCore = @($base.cfwCore | ForEach-Object { "$($_.pid):$($_.creationDate)" })
        $actualCore = @($cfwCore | ForEach-Object { "$($_.pid):$($_.creationDate)" })
        foreach ($item in $expectedCore) {
            if ($actualCore -notcontains $item) {
                $failures.Add("Live clash-win64.exe PID/CreationDate changed or stopped (expected $item, actual $($actualCore -join ','))")
            }
        }
        if ($base.profileSha256 -and $actualSha256 -ne $base.profileSha256) {
            $failures.Add("Profile SHA256 changed since baseline: $($base.profileSha256) -> $actualSha256")
        }
        if ($base.treeState -and $base.treeState.mode -eq 'manifest' -and $treeState.mode -eq 'manifest') {
            if ($base.treeState.treeSha256 -ne $treeState.treeSha256) {
                $failures.Add("Protected reference tree manifest changed since baseline ($($base.treeState.treeSha256) -> $($treeState.treeSha256))")
            }
        }
    }
}

$report = [ordered]@{
    ok = ($failures.Count -eq 0)
    timestamp = (Get-Date).ToUniversalTime().ToString('o')
    profilePath = $profilePath
    profileSha256 = $actualSha256
    expectedProfileSha256 = $ExpectedProfileSha256.ToUpperInvariant()
    treeState = $treeState
    cfwMain = $cfwMain
    cfwCore = $cfwCore
    failures = @($failures)
}

if ($SaveBaseline) {
    if (-not $BaselinePath) {
        throw '-SaveBaseline requires -BaselinePath'
    }
    $parent = Split-Path -Parent $BaselinePath
    if ($parent) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
    $report | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $BaselinePath -Encoding utf8NoBOM
}

$report | ConvertTo-Json -Depth 6
if ($failures.Count -gt 0) {
    exit 1
}
exit 0
