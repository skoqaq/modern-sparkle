#Requires -Version 7.0
<#
.SYNOPSIS
  Fail-closed verification of Windows binaries against tools/binary-policy.json.

.DESCRIPTION
  Modes:
  - Default: classify every PE/catalog file, verify third-party pinned hashes and (for
    "preserve" entries) upstream Authenticode signatures. First-party/project-derived files
    are only checked for placement and unapproved existing signatures.
  - -Authenticode: dry-run signature audit. Verifies embedded Authenticode signatures
    (validity + RFC 3161 timestamp presence + expected signer thumbprint) WITHOUT signing
    anything. Third-party "hash-only" entries are reported but only fail when they carry an
    invalid signature. First-party/project-derived files fail when signed by an unapproved
    identity or with a legacy SHA-1 signature; NotSigned is accepted (builds sign later).
  - -PlacementAudit: build-time check that every first-party/project-derived file inside a
    bundle directory sits at a manifest-approved relative stage path (expectedRelPaths).
    Only meaningful for staged release trees; old reference installs will not satisfy it.
  - -Exclude: relative-path wildcards skipped by the walk (e.g. legacy payloads that are
    already pinned transitively by a verified archive digest elsewhere in the pipeline).
    Every excluded path is counted and reported so exclusions cannot be silent.
  - -RequireBypassRecords: with -Authenticode, additionally requires that every NotSigned
    first-party file is covered by a SIGNING-BYPASS.json record next to it.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string[]]$Path,
    [switch]$RequireProjectSignature,
    [switch]$Authenticode,
    [switch]$RequireBypassRecords,
    [switch]$PlacementAudit,
    [string[]]$Exclude = @()
)
$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $repoRoot 'ClashElectron/sign-policy.ps1')

$files = @()
$bundles = @()
foreach ($p in $Path) {
    if (-not (Test-Path -LiteralPath $p)) { throw "Verification path missing: $p" }
    $item = Get-Item -LiteralPath $p
    if ($item.PSIsContainer) {
        $bundles += $item.FullName
        $files += @(Get-ChildItem -LiteralPath $item.FullName -Recurse -File)
    } else {
        $files += $item
    }
}

$checked = 0
$excluded = 0
$unsignedFirstParty = [System.Collections.Generic.List[string]]::new()
foreach ($file in $files) {
    if ($file.Extension -notin '.exe', '.dll', '.cat') { continue }
    $skip = $false
    foreach ($bundle in $bundles) {
        if ($file.FullName.StartsWith($bundle, [StringComparison]::OrdinalIgnoreCase)) {
            $rel = $file.FullName.Substring($bundle.Length).TrimStart('\', '/').Replace('\', '/')
            foreach ($pattern in $Exclude) {
                if ($rel -like $pattern) { $skip = $true; break }
            }
        }
        if ($skip) { break }
    }
    if ($skip) { $excluded++; continue }
    $decision = Get-CfwBinaryDecision -Path $file.FullName
    if ($decision.Role -eq 'third-party') {
        Assert-CfwThirdPartySignature -Path $file.FullName -Decision $decision | Out-Null
        if ($Authenticode -and $decision.Action -eq 'preserve') {
            # Assert-CfwThirdPartySignature already proved validity + pinned thumbprint;
            # timestamp presence is the remaining dry-run-only requirement.
            $sig = Get-AuthenticodeSignature -LiteralPath $file.FullName
            if (-not $sig.TimeStamperCertificate) {
                throw "Third-party binary has no RFC 3161 timestamp: $($file.FullName)"
            }
        }
    } else {
        if ($decision.Action -eq 'append-sign') {
            Assert-CfwThirdPartySignature -Path $file.FullName -Decision $decision | Out-Null
        } elseif ($Authenticode) {
            $sig = Get-AuthenticodeSignature -LiteralPath $file.FullName
            if ("$($sig.Status)" -eq 'NotSigned') {
                $unsignedFirstParty.Add($file.FullName)
                if ($RequireProjectSignature) {
                    throw "First-party binary is missing an approved project signature: $($file.FullName) ($($sig.Status))"
                }
            } elseif ("$($sig.Status)" -ne 'Valid') {
                throw "First-party binary carries an invalid signature: $($file.FullName) ($($sig.Status))"
            } else {
                if (-not (Test-CfwSignatureAllowed $sig)) {
                    throw "First-party binary is signed by an unapproved identity: $($file.FullName) ($($sig.SignerCertificate.Subject))"
                }
                if (-not $sig.TimeStamperCertificate) {
                    throw "First-party signature lacks a timestamp: $($file.FullName)"
                }
                if ($file.Extension -in '.exe', '.dll' -and $sig.SignerCertificate.SignatureAlgorithm.FriendlyName -like 'sha1*') {
                    throw "First-party binary has a legacy SHA-1 signature: $($file.FullName)"
                }
            }
        } elseif ($RequireProjectSignature) {
            $sig = Get-AuthenticodeSignature -LiteralPath $file.FullName
            if (-not (Test-CfwSignatureAllowed $sig)) {
                throw "First-party binary is missing an approved project signature: $($file.FullName) ($($sig.Status))"
            }
        }
    }
    $checked++
}

# Placement audit: opt-in, build-time. Every first-party/project-derived file inside a bundle
# directory must live at a manifest-approved relative stage path.
if ($PlacementAudit) {
    foreach ($bundle in $bundles) {
        $candidates = @($files | Where-Object {
            $_.Extension -in '.exe', '.dll', '.cat' -and $_.FullName.StartsWith($bundle, [StringComparison]::OrdinalIgnoreCase)
        })
        $firstPartyPaths = @()
        foreach ($f in $candidates) {
            $d = Get-CfwBinaryDecision -Path $f.FullName
            if ($d.Role -in 'first-party', 'project-derived') { $firstPartyPaths += $f.FullName }
        }
        if ($firstPartyPaths.Count -gt 0) {
            Assert-CfwFirstPartyPlacement -Bundle $bundle -Paths $firstPartyPaths
        }
    }
}

if ($Authenticode -and $RequireBypassRecords) {
    foreach ($unsigned in $unsignedFirstParty) {
        $dir = [IO.Path]::GetDirectoryName($unsigned)
        $record = Join-Path $dir 'SIGNING-BYPASS.json'
        if (-not (Test-Path -LiteralPath $record -PathType Leaf)) {
            throw "Unsigned first-party binary without a SIGNING-BYPASS.json record: $unsigned"
        }
        $entries = @((Get-Content -LiteralPath $record -Raw | ConvertFrom-Json).entries)
        $covered = $false
        foreach ($e in $entries) {
            if ($e.sha256 -eq (Get-CfwBinarySha256 -Path $unsigned)) { $covered = $true; break }
        }
        if (-not $covered) {
            throw "Unsigned first-party binary is not covered by SIGNING-BYPASS.json: $unsigned"
        }
    }
}

Write-Host "binary-policy verification: $checked PE/catalog file(s) checked across $($Path.Count) path(s)$(if ($excluded) { " ($excluded excluded by -Exclude)" })$(if ($Authenticode) { ' (Authenticode dry-run: no signing performed)' })"
