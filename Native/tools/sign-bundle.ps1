#Requires -Version 7.0
param([Parameter(Mandatory)][string]$Bundle)
$ErrorActionPreference='Stop'
$repoRoot = Split-Path (Split-Path $PSScriptRoot)
$tool=& "$PSScriptRoot/windows-signtool.ps1"
. (Join-Path $repoRoot 'electron\sign-policy.ps1')
$toSign = [System.Collections.Generic.List[string]]::new()
$allFiles = @(Get-ChildItem -LiteralPath $Bundle -File -Recurse | Where-Object {$_.Extension -in '.dll','.exe','.ps1' -and $CfwSignSkipList -notcontains $_.Name})
foreach ($item in $allFiles) {
    $sig=Get-AuthenticodeSignature -LiteralPath $item.FullName
    $needsSignature=$sig.Status -eq 'NotSigned'
    if($sig.Status -eq 'Valid' -and $sig.SignatureType -eq 'Catalog'){
        & $tool verify /pa $item.FullName *> $null
        $needsSignature=$LASTEXITCODE -ne 0
    }
    if($needsSignature){ $toSign.Add($item.FullName) }
}
if ($toSign.Count -gt 0) {
    $cacheDir = Join-Path $repoRoot '.build\sign-cache'
    Write-Host "Signing $($toSign.Count) file(s) with cache at $cacheDir"
    $res = Invoke-CfwSignBatch -Target $toSign.ToArray() -Description 'Clash for Windows Native' -CacheDir $cacheDir
    Write-Host "Signed via $($res.Engine) ($($res.Label))"
} else {
    Write-Host "All $($allFiles.Count) bundle files already have valid embedded signatures; 0 signing calls used."
}
foreach ($item in $allFiles) {
    & $tool verify /pa $item.FullName | Out-Null
    if($LASTEXITCODE){throw "Embedded signature missing or invalid on $($item.FullName)"}
    if((Get-AuthenticodeSignature -LiteralPath $item.FullName).Status -ne 'Valid'){throw "Invalid signature on $($item.FullName)"}
}
