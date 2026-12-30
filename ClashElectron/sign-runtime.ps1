param([string]$StagePath)
$ErrorActionPreference = 'Stop'
$stageRel = if ($StagePath) { $StagePath } elseif ($env:CFW_RUNTIME_STAGE) { $env:CFW_RUNTIME_STAGE } else { '.build\runtime' }
$stage = if ([IO.Path]::IsPathRooted($stageRel)) { $stageRel } else { Join-Path (Split-Path $PSScriptRoot) $stageRel }
. (Join-Path $PSScriptRoot 'sign-policy.ps1')
$files = @(Get-ChildItem -LiteralPath $stage -Recurse -File | Where-Object { $_.Extension -in '.exe','.dll','.ps1' -and $_.FullName -notlike "$stage\data\*" -and $CfwSignSkipList -notcontains $_.Name })

# Strip deprecated SHA-1-only primary signatures (e.g., 2012 EnableLoopback.exe)
# so they get cleanly re-signed with SHA-256 + RFC 3161 timestamp.
$signTool = $null
foreach ($item in $files) {
    if ($item.Extension -notin '.exe','.dll') { continue }
    $sig = Get-AuthenticodeSignature -LiteralPath $item.FullName
    if ($sig.Status -eq 'Valid' -and $sig.SignerCertificate -and $sig.SignerCertificate.SignatureAlgorithm.FriendlyName -like 'sha1*') {
        if (-not $signTool) {
            $signTool = Get-CfwSignTool
            if (-not $signTool) { throw 'signtool.exe is required to strip legacy SHA-1 signatures.' }
        }
        Write-Host "Stripping legacy SHA-1 signature: $($item.FullName)"
        & $signTool remove /s $item.FullName | Out-Null
        if ($LASTEXITCODE) { throw "Failed to remove legacy SHA-1 signature: $($item.FullName)" }
    }
}

if (Test-CfwSsignBackend) {
    # Cloud backend: batch every unsigned PE through one win-sign-helper call. PowerShell
    # scripts cannot be signed by ssign, so they ship as plain text in CI builds.
    $unsigned = @($files | Where-Object { $_.Extension -in '.exe','.dll' -and (Get-AuthenticodeSignature -LiteralPath $_.FullName).Status -eq 'NotSigned' } | ForEach-Object { $_.FullName })
    if ($unsigned.Count) {
        Invoke-CfwCloudSign -Files $unsigned
    }
    foreach ($item in $files) {
        if ($item.Extension -eq '.ps1') { continue }
        $verification = Get-AuthenticodeSignature -LiteralPath $item.FullName
        if ($unsigned -contains $item.FullName) {
            # Files we just signed by cloud must come from an allowlisted certificate.
            if (-not (Test-CfwSignatureAllowed $verification)) {
                throw "Invalid signature: $($item.FullName)"
            }
        } elseif ($verification.Status -ne 'Valid') {
            # Pre-existing third-party signatures (Microsoft/Electron DLLs) only need to be valid.
            throw "Invalid signature: $($item.FullName)"
        }
        if ($verification.SignerCertificate -and $verification.SignerCertificate.SignatureAlgorithm.FriendlyName -like 'sha1*') {
            throw "Legacy SHA-1 signature remains: $($item.FullName)"
        }
    }
    return
}
$resolved = Resolve-CfwSigningCert
if (-not $resolved) { throw 'No signing certificate from ClashElectron/sign-policy.ps1 is available.' }
$cert = $resolved.Certificate
$id = $resolved.Thumbprint
Write-Host "Runtime stage signing: $($resolved.Label) ($id), $($resolved.DaysLeft) days left"
$files | ForEach-Object {
    $file=$_.FullName
    if ((Get-AuthenticodeSignature -LiteralPath $file).Status -eq 'NotSigned') {
        if ($_.Extension -eq '.ps1') {
            $sig = Set-AuthenticodeSignature -LiteralPath $file -Certificate $cert -HashAlgorithm SHA256 -TimestampServer $CfwSignTimestampUrls[0]
            if ($sig.Status -ne 'Valid') {throw "Signing failed for $file"}
        } else { & (Join-Path $PSScriptRoot 'sign.ps1') -File $file }
    }
    $verification = Get-AuthenticodeSignature -LiteralPath $file
    if ($verification.Status -ne 'Valid') {
        throw "Invalid signature: $file"
    }
    if ($_.Extension -in '.exe','.dll' -and $verification.SignerCertificate -and $verification.SignerCertificate.SignatureAlgorithm.FriendlyName -like 'sha1*') {
        throw "Legacy SHA-1 signature remains: $file"
    }
}
