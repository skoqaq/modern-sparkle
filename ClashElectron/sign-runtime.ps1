param([string]$StagePath)
$ErrorActionPreference = 'Stop'
$stageRel = if ($StagePath) { $StagePath } elseif ($env:CFW_RUNTIME_STAGE) { $env:CFW_RUNTIME_STAGE } else { '.build\runtime' }
$stage = if ([IO.Path]::IsPathRooted($stageRel)) { $stageRel } else { Join-Path (Split-Path $PSScriptRoot) $stageRel }
. (Join-Path $PSScriptRoot 'sign-policy.ps1')
$cloudSigning = Test-CfwSsignBackend

# Third-party files are never stripped or re-signed; validate their pinned hash/signature policy.
Assert-CfwPolicyThirdPartyFilesInBundle -Bundle $stage

$files = @(Get-ChildItem -LiteralPath $stage -Recurse -File | Where-Object { $_.Extension -in '.exe','.dll','.ps1' -and $_.FullName -notlike "$stage\data\*" })
$decisions = @{}
$firstParty = [System.Collections.Generic.List[object]]::new()
foreach ($item in $files) {
    $decision = Get-CfwBinaryDecision -Path $item.FullName
    $decisions[$item.FullName] = $decision
    if ($decision.Role -eq 'third-party') {
        Assert-CfwThirdPartySignature -Path $item.FullName -Decision $decision | Out-Null
        continue
    }
    $isPreship = ($decision.Entry -and $decision.Entry.signature -in @('sign-verified', 'append-sign'))
    if (-not $isPreship) {
        # First-party/project-derived files must sit at a manifest-approved stage path: the file
        # name alone never authorizes signing.
        Assert-CfwFirstPartyPlacement -Bundle $stage -Paths @($item.FullName)
    }
    if ($decision.Action -eq 'append-sign') {
        Assert-CfwThirdPartySignature -Path $item.FullName -Decision $decision | Out-Null
        $firstParty.Add($item)
        continue
    }
    $sig = Get-AuthenticodeSignature -LiteralPath $item.FullName
    if ([string]$sig.Status -eq 'Valid' -and -not (Test-CfwSignatureAllowed $sig)) {
        throw "First-party binary has an unapproved signature: $($item.FullName) ($($sig.SignerCertificate.Subject))"
    }
    if ([string]$sig.Status -notin @('Valid', 'NotSigned')) {
        throw "Refusing to replace an invalid or unknown signature on $($item.FullName): $($sig.Status)"
    }
    $firstParty.Add($item)
}

if ($cloudSigning) {
    $unsignedPe = @($firstParty | Where-Object {
        $d = $decisions[$_.FullName]
        $d.Action -ne 'append-sign' -and $_.Extension -in '.exe','.dll' -and (Get-AuthenticodeSignature -LiteralPath $_.FullName).Status -eq 'NotSigned'
    } | ForEach-Object { $_.FullName })
    $appendPe = @($firstParty | Where-Object { $decisions[$_.FullName].Action -eq 'append-sign' })
    foreach ($ap in $appendPe) {
        Write-Host "ssign backend: preserving original signature (dual-sign /as unsupported in ssign): $($ap.FullName)"
    }
    if ($unsignedPe.Count) {
        Invoke-CfwCloudSign -Files $unsignedPe
    }
} else {
    $resolved = Resolve-CfwSigningCert
    if (-not $resolved) { throw 'No signing certificate from ClashElectron/sign-policy.ps1 is available.' }
    $cert = $resolved.Certificate
    $id = $resolved.Thumbprint
    Write-Host "Runtime stage signing: $($resolved.Label) ($id), $($resolved.DaysLeft) days left"
    foreach ($item in $firstParty) {
        $d = $decisions[$item.FullName]
        if ($d.Action -eq 'append-sign') {
            if (-not (Test-CfwHasApprovedNestedSignature -Path $item.FullName)) {
                Invoke-CfwSignFile -File $item.FullName -Description 'Clash Electron' -ExpectedSha256 $d.Sha256 -Append | Out-Null
            }
            continue
        }
        if ([string](Get-AuthenticodeSignature -LiteralPath $item.FullName).Status -eq 'NotSigned') {
            if ($item.Extension -eq '.ps1') {
                $sig = Set-AuthenticodeSignature -LiteralPath $item.FullName -Certificate $cert -HashAlgorithm SHA256 -TimestampServer $CfwSignTimestampUrls[0]
                if ($sig.Status -ne 'Valid') { throw "First-party script signing failed for $($item.FullName)" }
            } else {
                & (Join-Path $PSScriptRoot 'sign.ps1') -File $item.FullName
            }
        }
    }
}

foreach ($item in $files) {
    $decision = $decisions[$item.FullName]
    if ($decision.Role -eq 'third-party') {
        Assert-CfwThirdPartySignature -Path $item.FullName -Decision $decision | Out-Null
        continue
    }
    if ($cloudSigning -and $item.Extension -eq '.ps1') {
        if ($decision.Action -eq 'append-sign') {
        Assert-CfwThirdPartySignature -Path $item.FullName -Decision $decision | Out-Null
        if (-not $cloudSigning -and -not (Test-CfwHasApprovedNestedSignature -Path $item.FullName)) {
            throw "Missing approved nested signature on $($item.FullName)"
        }
        continue
    }
    $verification = Get-AuthenticodeSignature -LiteralPath $item.FullName
        if (-not (Test-CfwSignatureAllowed $verification)) {
            # Loud bypass: ssign cannot sign scripts; record the unsigned output next to the stage.
            Write-CfwSigningBypass -Directory $stage -Reason 'CFW_SIGN_BACKEND=ssign skips .ps1 files' -Files @($item.FullName) -Warning 'First-party script intentionally unsigned by the cloud signing backend.'
        }
        continue
    }
    if ($decision.Action -eq 'append-sign') {
        Assert-CfwThirdPartySignature -Path $item.FullName -Decision $decision | Out-Null
        if (-not $cloudSigning -and -not (Test-CfwHasApprovedNestedSignature -Path $item.FullName)) {
            throw "Missing approved nested signature on $($item.FullName)"
        }
        continue
    }
    $verification = Get-AuthenticodeSignature -LiteralPath $item.FullName
    if (-not (Test-CfwSignatureAllowed $verification)) {
        throw "Missing or unapproved final signature on $($item.FullName): $($verification.Status)"
    }
    if ($item.Extension -in '.exe','.dll' -and $verification.SignerCertificate -and $verification.SignerCertificate.SignatureAlgorithm.FriendlyName -like 'sha1*') {
        throw "Legacy SHA-1 project signature remains on $($item.FullName)"
    }
}
