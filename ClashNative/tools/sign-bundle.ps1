#Requires -Version 7.0
param([Parameter(Mandatory)][string]$Bundle,[string]$Description='Clash Native')
$ErrorActionPreference='Stop'
$repoRoot = Split-Path (Split-Path $PSScriptRoot)
$tool=& "$PSScriptRoot/windows-signtool.ps1"
. (Join-Path $repoRoot 'ClashElectron\sign-policy.ps1')
$cloudSigning = Test-CfwSsignBackend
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
    $peFiles = @($toSign | Where-Object { [IO.Path]::GetExtension($_).ToLowerInvariant() -ne '.ps1' })
    $psFiles = @($toSign | Where-Object { [IO.Path]::GetExtension($_).ToLowerInvariant() -eq '.ps1' })
    if ($cloudSigning) {
        if ($peFiles.Count -gt 0) {
            Write-Host "Signing $($peFiles.Count) PE file(s) with ssign (cache at $cacheDir)"
            Invoke-CfwCloudSign -Files $peFiles -CacheDir $cacheDir
        }
        if ($psFiles.Count -gt 0) {
            Write-Host "ssign backend: leaving $($psFiles.Count) script file(s) unsigned"
        }
    } else {
        if ($peFiles.Count -gt 0) {
            Write-Host "Signing $($peFiles.Count) PE file(s) with cache at $cacheDir"
            $res = Invoke-CfwSignBatch -Target $peFiles -Description $Description -CacheDir $cacheDir
            Write-Host "Signed via $($res.Engine) ($($res.Label))"
        }
        if ($psFiles.Count -gt 0) {
            # win-sign-helper's .ps1 fallback currently hits a null -FilePath binding; sign .ps1 directly via signtool.
            Write-Host "Signing $($psFiles.Count) script file(s) via signtool"
            foreach ($psFile in $psFiles) {
                Invoke-CfwSignFile -File $psFile -Description $Description | Out-Null
            }
        }
    }
} else {
    Write-Host "All $($allFiles.Count) bundle files already have valid embedded signatures; 0 signing calls used."
}
foreach ($item in $allFiles) {
    if ($cloudSigning -and [IO.Path]::GetExtension($item.FullName).ToLowerInvariant() -eq '.ps1') { continue }
    & $tool verify /pa $item.FullName | Out-Null
    if($LASTEXITCODE){throw "Embedded signature missing or invalid on $($item.FullName)"}
    if((Get-AuthenticodeSignature -LiteralPath $item.FullName).Status -ne 'Valid'){throw "Invalid signature on $($item.FullName)"}
}
