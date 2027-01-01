#Requires -Version 7.0
<#
.SYNOPSIS
  Fail-closed verification of Windows binaries against tools/binary-policy.json.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string[]]$Path,
    [switch]$RequireProjectSignature
)
$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $repoRoot 'ClashElectron/sign-policy.ps1')

$files = @()
foreach ($p in $Path) {
    if (-not (Test-Path -LiteralPath $p)) { throw "Verification path missing: $p" }
    $item = Get-Item -LiteralPath $p
    if ($item.PSIsContainer) {
        $files += @(Get-ChildItem -LiteralPath $item.FullName -Recurse -File)
    } else {
        $files += $item
    }
}

$checked = 0
foreach ($file in $files) {
    if ($file.Extension -notin '.exe', '.dll', '.cat') { continue }
    $decision = Get-CfwBinaryDecision -Path $file.FullName
    if ($decision.Role -eq 'third-party') {
        Assert-CfwThirdPartySignature -Path $file.FullName -Decision $decision | Out-Null
    } elseif ($RequireProjectSignature) {
        $sig = Get-AuthenticodeSignature -LiteralPath $file.FullName
        if (-not (Test-CfwSignatureAllowed $sig)) {
            throw "First-party binary is missing an approved project signature: $($file.FullName) ($($sig.Status))"
        }
    }
    $checked++
}
Write-Host "binary-policy verification: $checked PE/catalog file(s) checked across $($Path.Count) path(s)"
