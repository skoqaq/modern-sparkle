param([Parameter(Mandatory)][string]$File,[string]$Description='Clash Electron')
$ErrorActionPreference='Stop'
# Certificate choice and rotation live in sign-policy.ps1 so every product line agrees.
. (Join-Path $PSScriptRoot 'sign-policy.ps1')
$decision = Get-CfwBinaryDecision -Path $File
if ($decision.Role -eq 'third-party') {
    Assert-CfwThirdPartySignature -Path $File -Decision $decision | Out-Null
    Write-Host "Third-party binary left untouched (policy: $($decision.Action)): $File"
    return
}
$existing = Get-AuthenticodeSignature -LiteralPath $File
if ([string]$existing.Status -eq 'Valid') {
    if (Test-CfwSignatureAllowed $existing) {
        Write-Host "First-party binary already has an approved signature: $File"
        $existing | Select-Object Status,@{n='Certificate';e={$_.SignerCertificate.Thumbprint}},@{n='Publisher';e={$_.SignerCertificate.Subject}},@{n='Timestamp';e={$_.TimeStamperCertificate.Subject}}
        return
    }
    throw "Refusing to overwrite an unapproved existing signature: $File ($($existing.SignerCertificate.Subject))"
}
if (Test-CfwSsignBackend) {
    # Cloud ssign signs PE images only (including Inno's uninst.e*.tmp and .exe/.dll);
    # PowerShell scripts and catalogs stay unsigned in CI.
    $extension = [IO.Path]::GetExtension($File).ToLowerInvariant()
    if ($extension -eq '.ps1' -or $extension -eq '.cat') {
        Write-Host "ssign backend: leaving non-PE file unsigned: $File"
        Write-CfwSigningBypass -Directory ([IO.Path]::GetDirectoryName($File)) -Reason 'CFW_SIGN_BACKEND=ssign skips non-PE files' -Files @($File) -Warning 'File intentionally unsigned by the cloud signing backend.'
        return
    }
    Invoke-CfwCloudSign -Files @($File)
    $cloudSig = Get-AuthenticodeSignature -LiteralPath $File
    if (-not (Test-CfwSignatureAllowed $cloudSig)) { throw "Signature verification failed: $($cloudSig.Status) $($cloudSig.SignerCertificate.Thumbprint)" }
    $cloudSig | Select-Object Status,@{n='Certificate';e={$_.SignerCertificate.Thumbprint}},@{n='Publisher';e={$_.SignerCertificate.Subject}},@{n='Timestamp';e={$_.TimeStamperCertificate.Subject}}
    return
}
# The expected hash pins the bytes that were policy-vetted; Invoke-CfwSignFile re-checks the
# staged copy against it before letting signtool touch anything (TOCTOU guard).
$sig=Invoke-CfwSignFile -File $File -Description $Description -ExpectedSha256 $decision.Sha256
if (-not $sig) { throw "Refusing to sign third-party binary: $File" }
if (-not (Test-CfwSignatureAllowed $sig)) { throw "Signature verification failed: $($sig.Status) $($sig.SignerCertificate.Thumbprint)" }
$sig | Select-Object Status,@{n='Certificate';e={$_.SignerCertificate.Thumbprint}},@{n='Publisher';e={$_.SignerCertificate.Subject}},@{n='Timestamp';e={$_.TimeStamperCertificate.Subject}}
