#Requires -Version 7.0
param([Parameter(Mandatory)][string]$File,[string]$Description='Clash for Windows Native')
$ErrorActionPreference='Stop'
# Certificate choice and rotation live in the shared electron/sign-policy.ps1.
. (Join-Path (Split-Path (Split-Path $PSScriptRoot)) 'electron\sign-policy.ps1')
$sig=Invoke-CfwSignFile -File $File -Description $Description
if (-not $sig) { throw "Refusing to sign third-party binary: $File" }
if (-not (Test-CfwSignatureAllowed $sig)) { throw "Signature verification failed: $($sig.Status) $($sig.SignerCertificate.Thumbprint)" }
$sig | Select-Object Status,@{n='Certificate';e={$_.SignerCertificate.Thumbprint}},@{n='Publisher';e={$_.SignerCertificate.Subject}},@{n='Timestamp';e={$_.TimeStamperCertificate.Subject}}
