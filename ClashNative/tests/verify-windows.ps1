#Requires -Version 7.0
param([Parameter(Mandatory)][string]$Installer,
      [Parameter(Mandatory)][string]$Installed,[Parameter(Mandatory)][string]$Report)
$ErrorActionPreference='Stop'
$tool=& "$PSScriptRoot/../tools/windows-signtool.ps1"
$catalog = Join-Path $Installed 'resources.cat'
$validation = Test-FileCatalog -Path $Installed -CatalogFilePath $catalog -FilesToSkip @('resources.cat','unins000.exe','unins000.dat','unins000.msg') -Detailed
if($validation.Status -ne 'Valid'){throw "Installed files do not match the signed catalog"}
$rows = foreach($scope in @(@{Name='Setup';Path=$Installer},@{Name='Installed';Path=$Installed})){
    foreach($file in (Get-ChildItem -LiteralPath $scope.Path -Recurse -File | Where-Object {$_.Extension -in '.exe','.dll','.cat','.ps1'})){
        $sig=Get-AuthenticodeSignature -LiteralPath $file.FullName
        & $tool verify /pa $file.FullName | Out-Null
        if($LASTEXITCODE){throw "Embedded signature failed on $($file.FullName)"}
        if ($sig.Status -ne 'Valid'){throw "Invalid signature on $($file.FullName)"}
        $rel=if($scope.Name -eq 'Setup'){$file.Name}else{[IO.Path]::GetRelativePath($scope.Path,$file.FullName)}
        [PSCustomObject]@{Scope=$scope.Name;File=$rel;Method='Embedded';Status=$sig.Status.ToString();Publisher=$sig.SignerCertificate.Subject;Thumbprint=$sig.SignerCertificate.Thumbprint}
    }
}
$core = Get-AuthenticodeSignature -LiteralPath (Join-Path $Installed 'native/mihomo.exe')
. (Join-Path (Split-Path (Split-Path $PSScriptRoot)) 'ClashElectron\sign-policy.ps1')
if(!(Test-CfwSignatureAllowed $core)){throw "Mihomo publisher or timestamp verification failed: $($core.Status) $($core.SignerCertificate.Thumbprint)"}

if (!($rows | Where-Object {$_.File -eq 'unins000.exe' -and $_.Scope -eq 'Installed'})){throw 'Missing installed uninstaller'}
$catSig=Get-AuthenticodeSignature -LiteralPath $catalog
foreach($name in $validation.CatalogItems.Keys) {
    if(([IO.Path]::GetExtension($name)) -in '.exe','.dll','.ps1'){continue}
    $rows+=[PSCustomObject]@{Scope='Installed';File=$name;Method='Signed catalog';Status='Valid';Publisher=$catSig.SignerCertificate.Subject;Thumbprint=$catSig.SignerCertificate.Thumbprint}
}
$rows | Sort-Object Scope,File | Export-Csv -Path $Report -NoTypeInformation -Encoding utf8BOM
$rows | Group-Object Scope | Select-Object Name,Count

