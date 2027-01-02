#Requires -Version 7.0
param([Parameter(Mandatory)][ValidateSet('Classic','MIUIX')][string]$Edition,
      [Parameter(Mandatory)][string]$Editor,[string]$Version='',[switch]$SkipSign)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'version.ps1')
$Version = Get-CfwReleaseVersion $Version
$peVersion = ConvertTo-CfwPeVersion $Version
$root=Split-Path $PSScriptRoot
$suffix = if ($SkipSign) { "-unsigned" } else { "" }
$binary=Join-Path $root ".build\packages\ModernSparkle-$Edition$suffix.exe"
Copy-Item -LiteralPath "$root\.build\electron-unsigned.exe" -Destination $binary -Force
. (Join-Path $PSScriptRoot 'sign-policy.ps1')
if ($SkipSign) {
    $publisher = (Select-CfwSignPolicyEntry).Publisher
} else {
    $resolved = Resolve-CfwSigningCert
    # Cloud signing (CI) has no local private key; the policy entry still names the publisher.
    $publisher = if ($resolved) { $resolved.Publisher } else { (Select-CfwSignPolicyEntry).Publisher }
}
$title="ModernSparkle $Edition"
$original = "ModernSparkle-$Edition.exe"
for ($try = 1; $try -le 5; $try++) {
    & $Editor $binary --set-version-string CompanyName $publisher --set-version-string ProductName $title --set-version-string FileDescription $title --set-version-string OriginalFilename $original --set-version-string InternalName "CFWMihomo$Edition" --set-file-version $peVersion --set-product-version $Version --set-icon "$PSScriptRoot\app.ico"
    if ($LASTEXITCODE -eq 0) { break }
    Start-Sleep -Seconds 2
}
if ($LASTEXITCODE){throw 'Application resource edit failed.'}
if (-not $SkipSign) {
    & "$PSScriptRoot\sign.ps1" -File $binary -Description "Clash Electron $Edition"
}
$info=(Get-Item $binary).VersionInfo
if ($info.ProductName -ne $title -or $info.CompanyName -ne $publisher -or $info.OriginalFilename -ne $original -or $info.ProductVersion.Trim() -ne $Version){throw 'Application metadata verification failed.'}
$info | Select-Object CompanyName,ProductName,FileDescription,ProductVersion
