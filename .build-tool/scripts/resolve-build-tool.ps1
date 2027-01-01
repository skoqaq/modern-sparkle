#Requires -Version 7.0
<#
.SYNOPSIS
  Resolve canonical .build-tool paths with legacy fallbacks (pre-migration compatible).
#>
[CmdletBinding()]
param(
    [string]$RepoRoot = '',
    [switch]$Json,
    [switch]$SetProcessEnv
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'resolve-build-tool.lib.ps1')

if (-not $RepoRoot) { $RepoRoot = Get-CfwRepoRoot -Start $PSScriptRoot }
else { $RepoRoot = (Resolve-Path -LiteralPath $RepoRoot).Path }

$layout = Get-CfwBuildToolLayout -Root $RepoRoot

if ($SetProcessEnv) {
    Set-CfwBuildToolProcessEnv -Layout $layout
}

if ($Json) {
    $layout | ConvertTo-Json -Depth 6
}
else {
    $layout.GetEnumerator() | ForEach-Object {
        if ($_.Value -is [System.Collections.IDictionary] -and $_.Value.Contains('Label')) {
            $p = $_.Value.Path
            $src = $_.Value.Source
            if ($p) {
                Write-Output ("{0}={1} (via {2})" -f $_.Key, $p, $src)
            }
            else {
                Write-Output ("{0}=<missing> ({1})" -f $_.Key, $src)
            }
        }
        else {
            Write-Output ("{0}={1}" -f $_.Key, $_.Value)
        }
    }
}