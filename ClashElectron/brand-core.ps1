param(
    [Parameter(Mandatory)][string]$Editor,
    [Parameter(Mandatory)][string]$Core,
    [Parameter(Mandatory)][string]$Icon,
    [string]$Product = 'CFW Mihomo Core',
    [string]$Publisher,
    [string]$Version
)
$ErrorActionPreference = 'Stop'
# Windows Security Center lists firewall entries with the publisher and icon taken from the
# program file, and the upstream core ships without any version resource.
#
# No #Requires here on purpose: this script also runs on end-user machines from
# resources/maintenance when the in-app core updater replaces the binary, and those machines
# only have Windows PowerShell 5.1 and no signing certificate. Branding therefore derives the
# publisher name from the shared policy table and never needs a private key.
. (Join-Path $PSScriptRoot 'sign-policy.ps1')
if (-not $Publisher) { $Publisher = Get-CfwSignPublisher }
# rcedit cannot turn an already signed binary into one signtool accepts, so drop the old signature first.
if ((Get-AuthenticodeSignature -LiteralPath $Core).Status -ne 'NotSigned') {
    $tool = Get-CfwSignTool
    if (-not $tool) { throw 'signtool.exe is required to drop the existing core signature before rebranding.' }
    & $tool remove /s $Core
    if ($LASTEXITCODE) { throw 'Could not remove the existing core signature.' }
}
if (-not $Version) {
    $banner = & $Core -v
    if ($LASTEXITCODE) { throw 'The core executable did not report its version.' }
    if ("$banner" -notmatch '(\d+\.\d+\.\d+)') { throw "Unexpected core banner: $banner" }
    $Version = $Matches[1]
}
& $Editor $Core --set-version-string CompanyName $Publisher --set-version-string ProductName $Product --set-version-string FileDescription $Product --set-version-string InternalName 'mihomo' --set-version-string OriginalFilename 'mihomo.exe' --set-file-version $Version --set-product-version $Version --set-icon $Icon
if ($LASTEXITCODE) { throw 'Core resource edit failed.' }
$info = (Get-Item -LiteralPath $Core).VersionInfo
if ($info.CompanyName -ne $Publisher -or $info.ProductName -ne $Product -or $info.ProductVersion -ne $Version) { throw 'Core metadata verification failed.' }
$info | Select-Object CompanyName,ProductName,ProductVersion
