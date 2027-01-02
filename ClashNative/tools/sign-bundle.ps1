param([Parameter(Mandatory)][string]$Bundle,[string]$Description='Clash Native')
$ErrorActionPreference='Stop'
$repoRoot = Split-Path (Split-Path $PSScriptRoot)
. (Join-Path $repoRoot 'ClashElectron\sign-policy.ps1')
$cloudSigning = Test-CfwSsignBackend

# Verify every third-party file present in the bundle against its pinned hash/signature policy first.
Assert-CfwPolicyThirdPartyFilesInBundle -Bundle $Bundle

$allFiles = @(Get-ChildItem -LiteralPath $Bundle -File -Recurse | Where-Object {$_.Extension -in '.dll','.exe','.ps1'})
$toSign = [System.Collections.Generic.List[string]]::new()
$toAppend = [System.Collections.Generic.List[string]]::new()
$decisions = @{}
foreach ($item in $allFiles) {
    $decision = Get-CfwBinaryDecision -Path $item.FullName
    $decisions[$item.FullName] = $decision
    if ($decision.Role -eq 'third-party') {
        Assert-CfwThirdPartySignature -Path $item.FullName -Decision $decision | Out-Null
        continue
    }
    if ($decision.Action -eq 'append-sign') {
        Assert-CfwThirdPartySignature -Path $item.FullName -Decision $decision | Out-Null
        if (-not $cloudSigning -and -not (Test-CfwHasApprovedNestedSignature -Path $item.FullName)) {
            $toAppend.Add($item.FullName)
        } elseif ($cloudSigning) {
            Write-Host "ssign backend: preserving original signature (dual-sign /as unsupported in ssign): $($item.FullName)"
        }
        continue
    }
    $sig = Get-AuthenticodeSignature -LiteralPath $item.FullName
    if ([string]$sig.Status -eq 'Valid') {
        if (-not (Test-CfwSignatureAllowed $sig)) {
            throw "First-party binary has an unapproved signature: $($item.FullName) ($($sig.SignerCertificate.Subject))"
        }
        if ($item.Extension -in '.exe','.dll' -and $sig.SignerCertificate -and $sig.SignerCertificate.SignatureAlgorithm.FriendlyName -like 'sha1*') {
            throw "First-party binary has a legacy SHA-1 signature: $($item.FullName)"
        }
        continue
    }
    if ([string]$sig.Status -ne 'NotSigned') {
        throw "Refusing to replace an invalid or unknown signature on $($item.FullName): $($sig.Status)"
    }
    $toSign.Add($item.FullName)
}
if ($toSign.Count -gt 0) {
    $cacheDir = Join-Path $repoRoot '.build\sign-cache'
    $peFiles = @($toSign | Where-Object { [IO.Path]::GetExtension($_).ToLowerInvariant() -ne '.ps1' })
    $psFiles = @($toSign | Where-Object { [IO.Path]::GetExtension($_).ToLowerInvariant() -eq '.ps1' })
    if ($cloudSigning) {
        if ($peFiles.Count -gt 0) {
            Write-Host "Signing $($peFiles.Count) first-party PE file(s) with ssign (cache at $cacheDir)"
            Invoke-CfwCloudSign -Files $peFiles -CacheDir $cacheDir
        }
        if ($psFiles.Count -gt 0) {
            Write-Host "ssign backend: leaving $($psFiles.Count) first-party script file(s) unsigned"
            Write-CfwSigningBypass -Directory $Bundle -Reason 'CFW_SIGN_BACKEND=ssign skips .ps1 files' -Files $psFiles -Warning 'First-party scripts intentionally unsigned by the cloud signing backend.'
        }
    } else {
        if ($peFiles.Count -gt 0) {
            Write-Host "Signing $($peFiles.Count) first-party PE file(s) with cache at $cacheDir"
            $res = Invoke-CfwSignBatch -Target $peFiles -Description $Description -CacheDir $cacheDir
            Write-Host "Signed via $($res.Engine) ($($res.Label))"
        }
        if ($psFiles.Count -gt 0) {
            # win-sign-helper's .ps1 fallback currently hits a null -FilePath binding; sign .ps1 directly via signtool.
            Write-Host "Signing $($psFiles.Count) first-party script file(s) via signtool"
            foreach ($psFile in $psFiles) {
                Invoke-CfwSignFile -File $psFile -Description $Description -ExpectedSha256 $decisions[$psFile].Sha256 | Out-Null
            }
        }
    }
} else {
    Write-Host "All $($allFiles.Count) first-party bundle files already have valid approved signatures; 0 signing calls used."
}
if ($toAppend.Count -gt 0) {
    Write-Host "Dual-signing $($toAppend.Count) audited helper file(s) with /as"
    foreach ($appendFile in $toAppend) {
        Invoke-CfwSignFile -File $appendFile -Description $Description -ExpectedSha256 $decisions[$appendFile].Sha256 -Append | Out-Null
    }
}
foreach ($item in $allFiles) {
    $decision = $decisions[$item.FullName]
    if ($decision.Role -eq 'third-party') {
        Assert-CfwThirdPartySignature -Path $item.FullName -Decision $decision | Out-Null
        continue
    }
    if ($decision.Action -eq 'append-sign') {
        Assert-CfwThirdPartySignature -Path $item.FullName -Decision $decision | Out-Null
        if (-not $cloudSigning -and -not (Test-CfwHasApprovedNestedSignature -Path $item.FullName)) {
            throw "Missing approved nested signature on $($item.FullName)"
        }
        continue
    }
    if ($cloudSigning -and [IO.Path]::GetExtension($item.FullName).ToLowerInvariant() -eq '.ps1') { continue }
    $finalSig = Get-AuthenticodeSignature -LiteralPath $item.FullName
    if (-not (Test-CfwSignatureAllowed $finalSig)) {
        throw "Missing or unapproved final signature on $($item.FullName): $($finalSig.Status)"
    }
    if ($item.Extension -in '.exe','.dll' -and $finalSig.SignerCertificate -and $finalSig.SignerCertificate.SignatureAlgorithm.FriendlyName -like 'sha1*') {
        throw "Legacy SHA-1 project signature remains on $($item.FullName)"
    }
}
