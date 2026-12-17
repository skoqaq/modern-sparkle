#Requires -Version 7.0
param([Parameter(Mandatory)][string]$Bundle)
$ErrorActionPreference='Stop'
$tool=& "$PSScriptRoot/windows-signtool.ps1"
Get-ChildItem -LiteralPath $Bundle -File -Recurse | Where-Object {$_.Extension -in '.dll','.exe','.ps1'} | ForEach-Object {
    $sig=Get-AuthenticodeSignature -LiteralPath $_.FullName
    $needsSignature=$sig.Status -eq 'NotSigned'
    if($sig.Status -eq 'Valid' -and $sig.SignatureType -eq 'Catalog'){
        & $tool verify /pa $_.FullName *> $null
        $needsSignature=$LASTEXITCODE -ne 0
    }
    if($needsSignature){ & "$PSScriptRoot/sign.ps1" -File $_.FullName }
    & $tool verify /pa $_.FullName | Out-Null
    if($LASTEXITCODE){throw "Embedded signature missing or invalid on $($_.FullName)"}
    if((Get-AuthenticodeSignature -LiteralPath $_.FullName).Status -ne 'Valid'){throw "Invalid signature on $($_.FullName)"}
}
