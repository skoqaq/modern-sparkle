#Requires -Version 7.0
<#
.SYNOPSIS
Checks Conventional Commits style for a commit range. Read-only: never rewrites history.

.DESCRIPTION
Validates every commit in <Range> (default: origin/main..HEAD) against the repo
conventions documented in AGENTS.md:
  - Subject matches Conventional Commits: <type>(<scope>)?: <subject>
  - Types: feat fix docs style refactor perf test build ci chore revert
  - Subject is lowercase imperative (first word lowercase), single line, no
    trailing period, no emoji
  - No AI co-author/signature trailers (Co-Authored-By with bot markers,
    "Generated with", etc.)
  - No fabricated issue numbers: "Fixes #N" only allowed when N is referenced
    in an approved tracker (skipped here: we simply require no bare "#N" in
    subjects unless the commit body explains it; subjects with "(#N)" suffixes
    from merges are reported)

.PARAMETER Range
Git revision range to check. Default 'origin/main..HEAD'.

.PARAMETER Max
Maximum commits to inspect (newest first). Default 50.

.EXAMPLE
pwsh -File tools/check-commit-style.ps1 -Range 'origin/main..HEAD'
#>
[CmdletBinding()]
param(
    [string]$Range = 'origin/main..HEAD',
    [int]$Max = 50
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)

$types = 'feat|fix|docs|style|refactor|perf|test|build|ci|chore|revert'
$subjectRegex = "^(?<type>$types)(?<scope>\([a-z0-9._/-]+\))?(?<bang>!)?: (?<subject>\S.*)$"
$botTrailers = 'Co-Authored-By: .*(copilot|claude|openai|anthropic|gemini|cursor|bot\b|\[bot\])',
               'Generated (with|by) .*(AI|Copilot|Claude|GPT|Gemini)',
               'Co-authored-by: .*(copilot|claude|openai|anthropic|gemini|cursor|bot\b|\[bot\])'
$emojiRegex = '[\uD83C-\uD83E\u2600-\u27BF\u2B00-\u2BFF\uFE0F]'

$hashes = @(& git rev-list --max-count=$Max $Range)
if ($LASTEXITCODE) { throw "git rev-list failed for range '$Range'" }
if (-not $hashes) {
    Write-Host "check-commit-style: no commits in range '$Range' - OK"
    exit 0
}

$problems = 0
foreach ($h in $hashes) {
    $short = (& git log -1 --format=%h $h)
    $subject = (& git log -1 --format=%s $h)
    $body = (& git log -1 --format=%b $h) -join "`n"

    $issues = [System.Collections.Generic.List[string]]::new()

    if ($subject -notmatch $subjectRegex) {
        $issues.Add("subject does not match <type>(<scope>)?: <subject> ('$subject')")
    } else {
        $word = ($subject -split ' ')[0] -replace "^($types)(\([^)]*\))?:", ''
        if ($word -cmatch '^[A-Z]') { $issues.Add("subject should start lowercase ('$word')") }
    }
    if ($subject -match $emojiRegex) { $issues.Add('subject contains emoji') }
    if ($subject -match '[.]$') { $issues.Add('subject ends with a period') }
    if ($subject -match '\s{2,}') { $issues.Add('subject has double spaces') }
    foreach ($t in $botTrailers) {
        if ($body -match $t) { $issues.Add("AI co-author/signature trailer matches '$t'") }
    }
    if ($subject -match '\(#\d+\)$') { $issues.Add('subject carries a bare PR number suffix') }

    if ($issues.Count -gt 0) {
        $problems += $issues.Count
        Write-Host "FAIL $short $subject"
        foreach ($i in $issues) { Write-Host "     - $i" }
    } else {
        Write-Host "ok   $short $subject"
    }
}

if ($problems -gt 0) {
    Write-Host "check-commit-style: $problems problem(s) in $($hashes.Count) commit(s)"
    exit 1
}
Write-Host "check-commit-style: $($hashes.Count) commit(s) OK"
