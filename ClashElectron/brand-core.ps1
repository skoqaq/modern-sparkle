param(
    [Parameter(Mandatory)][string]$Editor,
    [Parameter(Mandatory)][string]$Core,
    [Parameter(Mandatory)][string]$Icon,
    [string]$Product = 'CFW Mihomo Core',
    [string]$Publisher,
    [string]$Version,
    [string]$ExpectedUpstreamSha256,
    [string]$UpstreamSource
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

# Provenance gate: the pre-branding core bytes must be pinned before any resource edit.
# - ExpectedUpstreamSha256 given: the staged core must hash to exactly that value
#   (prepare.ps1 passes the manifest upstream hash; maintenance.ps1 passes the digest
#   verified against GitHub release metadata moments earlier).
# - No hash given: fall back to the manifest's pinned upstream hashes for mihomo.exe and
#   require a match; a file matching neither is refused.
$preBrandSha256 = Get-CfwBinarySha256 -Path $Core
$upstreamSource = $UpstreamSource
if ($ExpectedUpstreamSha256) {
    if ($preBrandSha256 -ne $ExpectedUpstreamSha256.ToLowerInvariant()) {
        throw "Core hash does not match the verified upstream artifact: $Core ($preBrandSha256 != $ExpectedUpstreamSha256)."
    }
} else {
    $matchedUpstream = $null
    $policy = Get-CfwBinaryPolicy
    $entry = @($policy.projectDerived | Where-Object { $_.name -ieq 'mihomo.exe' }) | Select-Object -First 1
    if ($entry) {
        $matchedUpstream = @($entry.upstreamHashes | Where-Object { $_.sha256.ToLowerInvariant() -eq $preBrandSha256 }) | Select-Object -First 1
        if ($matchedUpstream) { $upstreamSource = $matchedUpstream.source }
    }
    if (-not $matchedUpstream) {
        throw "Core is not a pinned upstream mihomo binary and no -ExpectedUpstreamSha256 was supplied: $Core ($preBrandSha256)."
    }
}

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

# Record the branding provenance next to the binary: Get-CfwBinaryDecision trusts a branded
# mihomo.exe only when this record ties its post-branding hash back to a pinned upstream hash.
$postBrandSha256 = Get-CfwBinarySha256 -Path $Core
$prov = [PSCustomObject]@{
    schema          = 1
    tool            = 'brand-core.ps1'
    coreName        = 'mihomo.exe'
    preBrandSha256  = $preBrandSha256
    postBrandSha256 = $postBrandSha256
    upstreamSource  = $upstreamSource
    publisher       = $Publisher
    product         = $Product
    version         = $Version
    brandedUtc      = (Get-Date).ToUniversalTime().ToString('o')
}
[IO.File]::WriteAllText("$Core.provenance.json", (ConvertTo-Json -InputObject $prov -Depth 4) + [Environment]::NewLine)
$info | Select-Object CompanyName,ProductName,ProductVersion
