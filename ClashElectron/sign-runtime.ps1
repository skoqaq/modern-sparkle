param([string]$StagePath)
$ErrorActionPreference = 'Stop'
$stageRel = if ($StagePath) { $StagePath } elseif ($env:CFW_RUNTIME_STAGE) { $env:CFW_RUNTIME_STAGE } else { '.build\runtime' }
$stage = Join-Path (Split-Path $PSScriptRoot) $stageRel
. (Join-Path $PSScriptRoot 'sign-policy.ps1')
$resolved = Resolve-CfwSigningCert
if (-not $resolved) { throw 'No signing certificate from ClashElectron/sign-policy.ps1 is available.' }
$cert = $resolved.Certificate
$id = $resolved.Thumbprint
Write-Host "Runtime stage signing: $($resolved.Label) ($id), $($resolved.DaysLeft) days left"
Get-ChildItem -LiteralPath $stage -Recurse -File | Where-Object { $_.Extension -in '.exe','.dll','.ps1' -and $_.FullName -notlike "$stage\data\*" -and $CfwSignSkipList -notcontains $_.Name } | ForEach-Object {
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
