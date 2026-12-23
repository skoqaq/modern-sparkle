param([string]$StagePath)
$ErrorActionPreference = 'Stop'
$stageRel = if ($StagePath) { $StagePath } elseif ($env:CFW_RUNTIME_STAGE) { $env:CFW_RUNTIME_STAGE } else { '.build\runtime' }
$stage = if ([IO.Path]::IsPathRooted($stageRel)) { $stageRel } else { Join-Path (Split-Path $PSScriptRoot) $stageRel }
. (Join-Path $PSScriptRoot 'sign-policy.ps1')
$files = @(Get-ChildItem -LiteralPath $stage -Recurse -File | Where-Object { $_.Extension -in '.exe','.dll','.ps1' -and $_.FullName -notlike "$stage\data\*" -and $CfwSignSkipList -notcontains $_.Name })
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
    if ((Get-AuthenticodeSignature -LiteralPath $file).Status -ne 'Valid') {
        throw "Invalid signature: $file"
    }
}
