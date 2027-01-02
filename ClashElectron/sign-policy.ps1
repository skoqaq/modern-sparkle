# Shared Authenticode signing policy for every product line in this tree
# (ClashElectron/, ClashNative/, ClashModern/). Windows PowerShell 5.1 compatible on purpose:
# the shipped copies run on end-user machines that only have the inbox shell, so there is
# no #Requires, no ternary operator, no ConvertFrom-Json -AsHashtable and no .NET Core-only API.
#
# The file is kept pure ASCII so it reads correctly as UTF-8 without BOM under a cp936
# console; the one non-ASCII publisher name is built from code points at runtime.

$CfwSignPolicy = @(
    @{ Thumbprint = 'CBCD43F61E43A07005531792A481ACB4ABF40F00'; Label = 'Certum CHEN JIAQI (primary)';    Publisher = 'CHEN JIAQI';                                       NotAfter = '2027-12-13' }
    @{ Thumbprint = 'F52A1927506131BEF3BD0F1DB7031F036BA532CB'; Label = 'Certum secondary CN';            Publisher = "$([char]0x9648)$([char]0x4F73)$([char]0x7941)"; NotAfter = '2027-12-12' }
    @{ Thumbprint = '62A750E52579B90B4FC87BE2010AF0D5493016E0'; Label = 'Moecloud SAKO-LAB SHA384';       Publisher = 'Moecloud Information (Shanghai) Co Ltd';        NotAfter = '2029-10-01' }
    @{ Thumbprint = '074C16A79C04B5B6A6B115DD7970424541923C25'; Label = 'Moecloud legacy pin';            Publisher = 'Moecloud Information (Shanghai) Co Ltd';        NotAfter = '2029-10-01' }
    @{ Thumbprint = '6EED79B14E74EC05FAF972C0671E174A770AB6EF'; Label = 'Moecloud RSA4096 machine store'; Publisher = 'Moecloud Information (Shanghai) Co Ltd';        NotAfter = '2030-08-07' }
)

# Rotation rule chosen by the owner: keep using the primary certificate and switch automatically
# only when it comes within this many days of expiry (or disappears from the store). Frequent
# rotation is avoided on purpose because SmartScreen reputation is per-certificate.
$CfwSignRotationDays = 30

# Certum first (matches the primary certificate), DigiCert as the RFC 3161 fallback.
$CfwSignTimestampUrls = @('http://time.certum.pl', 'http://timestamp.digicert.com')

# Third-party binaries we redistribute but did not build. They stay unsigned on purpose so our
# certificate does not vouch for someone else's code; each one ships with its own licence text.
$CfwSignSkipList = @('rcedit-x64.exe', 'rcedit.exe')

function Get-CfwSignPolicy {
    return $CfwSignPolicy
}

# Allowlist used by verification gates: a signature is acceptable when it was made by any
# certificate this policy would ever have selected, so gates keep passing across a rotation.
function Get-CfwSignAllowlist {
    return @($CfwSignPolicy | ForEach-Object { $_.Thumbprint.ToUpperInvariant() })
}

function Get-CfwSignTool {
    $kits = Join-Path ${env:ProgramFiles(x86)} 'Windows Kits\10\bin'
    if (-not (Test-Path $kits)) { return $null }
    $tool = Get-ChildItem $kits -Filter signtool.exe -File -Recurse -ErrorAction SilentlyContinue |
        Where-Object { $_.Directory.Name -eq 'x64' } |
        Sort-Object { try { [version]$_.Directory.Parent.Name } catch { [version]'0.0' } } -Descending |
        Select-Object -First 1
    if ($tool) { return $tool.FullName }
    return $null
}

# Which policy entry is in charge right now. Works without a private key, because end-user
# machines must still brand binaries with the correct publisher name even though they cannot sign.
function Select-CfwSignPolicyEntry {
    param([int]$MinDaysLeft = $CfwSignRotationDays)
    $now = Get-Date
    foreach ($entry in $CfwSignPolicy) {
        $expires = [datetime]::ParseExact($entry.NotAfter, 'yyyy-MM-dd', $null)
        if (($expires - $now).TotalDays -ge $MinDaysLeft) { return $entry }
    }
    return $CfwSignPolicy[$CfwSignPolicy.Count - 1]
}

function Get-CfwSignPublisher {
    $resolved = Resolve-CfwSigningCert
    if ($resolved) { return $resolved.Publisher }
    return (Select-CfwSignPolicyEntry).Publisher
}

function Resolve-CfwSigningCert {
    param(
        [int]$MinDaysLeft = $CfwSignRotationDays,
        [switch]$AnyValid
    )
    $now = Get-Date
    $skipped = @()
    foreach ($entry in $CfwSignPolicy) {
        $id = $entry.Thumbprint
        $cert = Get-Item "Cert:\CurrentUser\My\$id", "Cert:\LocalMachine\My\$id" -ErrorAction SilentlyContinue |
            Where-Object { $_.HasPrivateKey } | Select-Object -First 1
        if (-not $cert) { $skipped += "$($entry.Label): absent"; continue }
        $days = ($cert.NotAfter - $now).TotalDays
        if ($AnyValid -or $days -ge $MinDaysLeft) {
            return [PSCustomObject]@{
                Certificate  = $cert
                Thumbprint   = $id.ToUpperInvariant()
                Label        = $entry.Label
                Publisher    = $cert.GetNameInfo([Security.Cryptography.X509Certificates.X509NameType]::SimpleName, $false)
                NotAfter     = $cert.NotAfter
                DaysLeft     = [math]::Round($days, 1)
                MachineStore = [bool]($cert.PSParentPath -like '*LocalMachine*')
                Skipped      = $skipped
            }
        }
        $skipped += "$($entry.Label): expires in $([math]::Round($days, 1))d"
    }
    return $null
}

function Test-CfwSignatureAllowed {
    param([Parameter(Mandatory)]$Signature)
    if (-not $Signature) { return $false }
    if ("$($Signature.Status)" -ne 'Valid') { return $false }
    if (-not $Signature.TimeStamperCertificate) { return $false }
    $thumb = $Signature.SignerCertificate.Thumbprint
    if (-not $thumb) { return $false }
    return ((Get-CfwSignAllowlist) -contains $thumb.ToUpperInvariant())
}

# Single-file signing used by shipped scripts (end-user machines): signtool only, never Python.
#
# TOCTOU mitigation: the file is copied to a private temp staging file and the copy's content
# hash is re-checked against the hash the policy decision was made on (pass -ExpectedSha256).
# signtool signs the staged copy, the signed copy is verified, and only then is it moved back
# onto the original path with an atomic File.Replace. A file swapped in between classification
# and signing therefore signs the vetted bytes, never the swapped-in ones.
function Invoke-CfwSignFile {
    param(
        [Parameter(Mandatory)][string]$File,
        [string]$Description = 'CFW Mihomo',
        [string]$Thumbprint,
        [switch]$MachineStore,
        [string]$ExpectedSha256
    )
    if ($CfwSignSkipList -contains (Split-Path $File -Leaf)) { return $null }
    $tool = Get-CfwSignTool
    if (-not $tool) { throw 'signtool.exe from the Windows SDK is required to sign.' }
    $id = $Thumbprint
    $useMachine = [bool]$MachineStore
    if (-not $id) {
        $resolved = Resolve-CfwSigningCert
        if (-not $resolved) { throw 'No signing certificate from the policy is available.' }
        $id = $resolved.Thumbprint
        $useMachine = $resolved.MachineStore
    }
    $ext = [IO.Path]::GetExtension($File).ToLowerInvariant()
    $staged = Join-Path ([IO.Path]::GetDirectoryName($File)) ((Split-Path $File -Leaf) + '.cfw-sign-' + [Guid]::NewGuid().ToString('N') + '.tmp')
    try {
        Copy-Item -LiteralPath $File -Destination $staged -Force
        if ($ExpectedSha256) {
            $stagedHash = (Get-FileHash -LiteralPath $staged -Algorithm SHA256).Hash.ToLowerInvariant()
            if ($stagedHash -ne $ExpectedSha256.ToLowerInvariant()) {
                throw "File changed between policy verification and signing (TOCTOU guard): $File ($stagedHash != $ExpectedSha256)."
            }
        }
        if ($ext -eq '.ps1' -or $ext -eq '.cat') {
            # Set-AuthenticodeSignature only signs recognized extensions, so stage with the original
            # extension and keep signtool for PE images only.
            $signedStage = Join-Path ([IO.Path]::GetDirectoryName($staged)) ((Split-Path $File -Leaf) + '.cfw-sign-' + [Guid]::NewGuid().ToString('N') + $ext)
            [IO.File]::Move($staged, $signedStage)
            $staged = $signedStage
            $cert = Get-Item "Cert:\CurrentUser\My\$id", "Cert:\LocalMachine\My\$id" -ErrorAction SilentlyContinue |
                Where-Object { $_.HasPrivateKey -and $_.Thumbprint -ieq $id } | Select-Object -First 1
            if (-not $cert) { throw "Signing certificate $id is not available for $ext signing." }
            $scriptSig = $null
            foreach ($tsa in $CfwSignTimestampUrls) {
                $scriptSig = Set-AuthenticodeSignature -LiteralPath $staged -Certificate $cert -HashAlgorithm SHA256 -TimestampServer $tsa
                if ($scriptSig.Status -eq 'Valid') { break }
                # A failed timestamped attempt leaves no signature block behind, but restore the
                # unsigned bytes before retrying so a partial write cannot poison the next try.
                Copy-Item -LiteralPath $File -Destination $staged -Force
            }
            if (-not $scriptSig -or $scriptSig.Status -ne 'Valid') { throw "Signature signing failed for $File ($($scriptSig.Status))." }
        } else {
            $store = @('/s', 'My')
            if ($useMachine) { $store += '/sm' }
            $signArgs = @('sign', '/sha1', $id) + $store + @('/fd', 'SHA256', '/tr', $CfwSignTimestampUrls[0], '/td', 'SHA256')
            if ($Description) { $signArgs += @('/d', $Description) }
            $signArgs += $staged
            & $tool @signArgs
            $code = $LASTEXITCODE
            if ($code -and $CfwSignTimestampUrls.Count -gt 1) {
                # A single TSA outage must not fail a release build; retry once against the fallback.
                $signArgs[$signArgs.IndexOf('/tr') + 1] = $CfwSignTimestampUrls[1]
                & $tool @signArgs
                $code = $LASTEXITCODE
            }
            if ($code) { throw "Signing failed for $File (signtool exit $code)." }
        }
        $sig = Get-AuthenticodeSignature -LiteralPath $staged
        if ("$($sig.Status)" -ne 'Valid') { throw "Signature on $File is $($sig.Status) after signing." }
        $backup = "$File.cfw-sign-backup.tmp"
        [IO.File]::Replace($staged, $File, $backup)
        [IO.File]::Delete($backup)
    } finally {
        Remove-Item -LiteralPath $staged -Force -ErrorAction SilentlyContinue
    }
    $sig = Get-AuthenticodeSignature -LiteralPath $File
    if ("$($sig.Status)" -ne 'Valid') { throw "Signature on $File is $($sig.Status) after moving the staged copy back." }
    return $sig
}

# Cloud signing backend for CI: headless Certum SimplySign through win-sign-helper + ssign.
# Selected with CFW_SIGN_BACKEND=ssign, or implicitly when no local policy certificate is
# installed but the CERTUM_EMAIL/CERTUM_OTP credentials are present (GitHub Actions).
function Test-CfwSsignBackend {
    $mode = $env:CFW_SIGN_BACKEND
    if ($mode) { return ($mode.ToLowerInvariant() -eq 'ssign') }
    if ($env:CERTUM_EMAIL -and ($env:CERTUM_OTP -or $env:CERTUM_TOKEN)) {
        return (-not (Resolve-CfwSigningCert))
    }
    return $false
}

function Invoke-CfwCloudSign {
    param(
        [Parameter(Mandatory)][string[]]$Files,
        [string]$CacheDir
    )
    $python = $null
    foreach ($candidate in @('python', 'py')) {
        $found = Get-Command $candidate -ErrorAction SilentlyContinue
        if ($found) { $python = $found.Source; break }
    }
    if (-not $python) { throw 'python is required for the ssign signing backend.' }
    if (-not $CacheDir) {
        $CacheDir = $env:CFW_SIGN_CACHE_DIR
        if (-not $CacheDir) { $CacheDir = Join-Path (Split-Path $PSScriptRoot) '.build\sign-cache' }
    }
    New-Item -ItemType Directory -Force -Path $CacheDir | Out-Null
    $helperArgs = @('-m', 'win_sign_helper', 'sign', '--backend', 'ssign', '--skip-signed', '--verify', '--retries', '2', '--cache-dir', $CacheDir, '--cache-mode', 'full')
    foreach ($name in $CfwSignSkipList) { $helperArgs += "--exclude=$name" }
    $helperArgs += $Files
    # Login can fail when a TOTP window rolls over mid-attempt. Wait past the
    # 30-second step before retrying so the next attempt uses a fresh code.
    $attempts = 4
    for ($attempt = 1; $attempt -le $attempts; $attempt++) {
        & $python @helperArgs
        if (-not $LASTEXITCODE) { return }
        if ($attempt -eq $attempts) { break }
        $wait = 35 + (5 * ($attempt - 1))
        Write-Host "[ssign] attempt $attempt failed (exit $LASTEXITCODE); retrying in $wait s for a fresh TOTP window."
        Start-Sleep -Seconds $wait
    }
    throw "win-sign-helper ssign failed (exit $LASTEXITCODE)."
}

# Batch signing used by build scripts: prefers win-sign-helper for its content-addressed cache
# (unchanged helper DLLs are not re-signed on every rebuild) and falls back to signtool when the
# helper is not installed. Never used on end-user machines.
function Invoke-CfwSignBatch {
    param(
        [Parameter(Mandatory)][string[]]$Target,
        [string]$Description = 'CFW Mihomo',
        [switch]$Recursive,
        [switch]$SkipSigned,
        [string]$CacheDir,
        [string[]]$Extensions = @('.exe', '.dll', '.ps1')
    )
    $resolved = Resolve-CfwSigningCert
    if (-not $resolved) { throw 'No signing certificate from the policy is available.' }
    if (-not $CacheDir) {
        $CacheDir = $env:CFW_SIGN_CACHE_DIR
        if (-not $CacheDir) { $CacheDir = Join-Path (Split-Path $PSScriptRoot) '.build\sign-cache' }
    }
    New-Item -ItemType Directory -Force -Path $CacheDir | Out-Null
    $exclude = @()
    foreach ($name in $CfwSignSkipList) { $exclude += "--exclude=$name" }
    $python = $null
    foreach ($candidate in @('python', 'py')) {
        $found = Get-Command $candidate -ErrorAction SilentlyContinue
        if ($found) { $python = $found.Source; break }
    }
    $helper = $false
    if ($python) {
        & $python -c "import win_sign_helper" 2>$null
        if ($LASTEXITCODE -eq 0) { $helper = $true }
    }
    if ($helper) {
        $helperArgs = @('-m', 'win_sign_helper', 'sign') + $Target
        $helperArgs += @('--backend', 'signtool', '--thumbprint', $resolved.Thumbprint, '--digest', 'sha256')
        $helperArgs += @('--timestamp-url', $CfwSignTimestampUrls[0])
        foreach ($fallback in ($CfwSignTimestampUrls | Select-Object -Skip 1)) { $helperArgs += @('--fallback-timestamp-url', $fallback) }
        $helperArgs += @('--retries', '2', '--cache-dir', $CacheDir, '--cache-mode', 'full', '--verify')
        if ($Recursive) { $helperArgs += @('-r', '--extensions', ($Extensions -join ',')) }
        if ($SkipSigned) { $helperArgs += '--skip-signed' }
        $helperArgs += $exclude
        & $python @helperArgs
        if ($LASTEXITCODE) { throw "win-sign-helper failed (exit $LASTEXITCODE)." }
        return [PSCustomObject]@{ Engine = 'win-sign-helper'; Thumbprint = $resolved.Thumbprint; Label = $resolved.Label; CacheDir = $CacheDir }
    }
    $files = @()
    foreach ($item in $Target) {
        if (Test-Path -LiteralPath $item -PathType Container) {
            $files += @(Get-ChildItem -LiteralPath $item -Recurse:$Recursive -File |
                Where-Object { $Extensions -contains $_.Extension.ToLowerInvariant() -and $CfwSignSkipList -notcontains $_.Name } |
                ForEach-Object { $_.FullName })
        } elseif (Test-Path -LiteralPath $item) {
            $files += $item
        }
    }
    foreach ($file in $files) {
        if ($SkipSigned -and (Test-CfwSignatureAllowed (Get-AuthenticodeSignature -LiteralPath $file))) { continue }
        Invoke-CfwSignFile -File $file -Description $Description | Out-Null
    }
    return [PSCustomObject]@{ Engine = 'signtool'; Thumbprint = $resolved.Thumbprint; Label = $resolved.Label; CacheDir = $CacheDir }
}

# ---------------------------------------------------------------------------
# Third-party binary policy (fail closed)
# ---------------------------------------------------------------------------
$script:CfwBinaryPolicyCache = $null

function Get-CfwBinaryPolicyPath {
    $candidates = @()
    if ($env:CFW_BINARY_POLICY) { $candidates += $env:CFW_BINARY_POLICY }
    $candidates += (Join-Path $PSScriptRoot 'binary-policy.json')
    $candidates += (Join-Path (Split-Path $PSScriptRoot) 'tools/binary-policy.json')
    $candidates += (Join-Path (Split-Path (Split-Path $PSScriptRoot)) 'tools/binary-policy.json')
    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path -LiteralPath $candidate -PathType Leaf)) { return $candidate }
    }
    throw 'Binary policy manifest (tools/binary-policy.json) not found.'
}

function Get-CfwBinaryPolicy {
    if ($null -ne $script:CfwBinaryPolicyCache) { return $script:CfwBinaryPolicyCache }
    $path = Get-CfwBinaryPolicyPath
    $script:CfwBinaryPolicyCache = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
    return $script:CfwBinaryPolicyCache
}

function Get-CfwBinarySha256 {
    param([Parameter(Mandatory)][string]$Path)
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

# Size bounds are a coarse identity check, never authorization on their own: a first-party
# filename only authorizes signing when the file also has a plausible build-output size
# (and, for project-derived cores, a pinned upstream hash or a provenance record).
function Test-CfwBinarySizeBound {
    param([Parameter(Mandatory)][int64]$Length, $Entry)
    if ($null -eq $Entry) { return $true }
    $min = $Entry.minBytes
    $max = $Entry.maxBytes
    if ($min -and $Length -lt [int64]$min) { return $false }
    if ($max -and $Length -gt [int64]$max) { return $false }
    return $true
}

# First-party / project-derived binaries additionally require placement evidence: the exact
# relative path inside the staging tree must be one the manifest declares. Build scripts call
# this before signing a whole stage; it is a build-time check and cannot run on end-user
# machines (they do not know the staging layout of a future build).
function Assert-CfwFirstPartyPlacement {
    param(
        [Parameter(Mandatory)][string]$Bundle,
        [Parameter(Mandatory)][string[]]$Paths
    )
    $policy = Get-CfwBinaryPolicy
    $rules = @()
    foreach ($entry in @($policy.projectDerived)) {
        foreach ($rel in @($entry.expectedRelPaths)) { $rules += @{ Pattern = $rel; Id = $entry.id } }
    }
    foreach ($entry in @($policy.firstPartyPatterns)) {
        if ($null -ne $entry -and $entry -isnot [string]) {
            foreach ($rel in @($entry.expectedRelPaths)) { $rules += @{ Pattern = $rel; Id = $entry.pattern } }
        }
    }
    if ($rules.Count -eq 0) { throw 'binary-policy.json declares no expectedRelPaths; placement check is misconfigured.' }
    $bundleFull = (Get-Item -LiteralPath $Bundle).FullName
    foreach ($p in $Paths) {
        $full = (Get-Item -LiteralPath $p).FullName
        if (-not $full.StartsWith($bundleFull, [StringComparison]::OrdinalIgnoreCase)) {
            throw "File is not inside the bundle: $p"
        }
        $rel = $full.Substring($bundleFull.Length).TrimStart('\', '/').Replace('\', '/')
        $matched = $false
        foreach ($rule in $rules) {
            if ($rel -like $rule.Pattern) { $matched = $true; break }
        }
        if (-not $matched) {
            throw "First-party binary is outside its manifest-approved stage path: $rel (no expectedRelPaths rule matches)"
        }
    }
}

# Project-derived cores carry a provenance record written by brand-core.ps1 next to the binary:
# <binary>.provenance.json. It is trusted only when the recorded pre-branding hash is a pinned
# upstream hash from the manifest and the recorded post-branding hash equals the file on disk.
function Test-CfwProjectProvenance {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)]$Entry, [Parameter(Mandatory)][string]$Hash)
    $provPath = "$Path.provenance.json"
    if (-not (Test-Path -LiteralPath $provPath -PathType Leaf)) { return $false }
    $prov = $null
    try { $prov = Get-Content -LiteralPath $provPath -Raw | ConvertFrom-Json } catch { return $false }
    if (-not $prov) { return $false }
    if ("$($prov.schema)" -ne '1') { return $false }
    if ("$($prov.tool)" -ne 'brand-core.ps1') { return $false }
    $upstream = @($Entry.upstreamHashes | Where-Object { "$($_.sha256)".ToLowerInvariant() -eq "$($prov.preBrandSha256)".ToLowerInvariant() })
    if ($upstream.Count -eq 0) { return $false }
    if ("$($prov.postBrandSha256)".ToLowerInvariant() -ne $Hash) { return $false }
    return $true
}

function Get-CfwBinaryDecision {
    param([Parameter(Mandatory)][string]$Path)
    $policy = Get-CfwBinaryPolicy
    $name = [IO.Path]::GetFileName($Path)
    $item = Get-Item -LiteralPath $Path
    $hash = Get-CfwBinarySha256 -Path $Path
    $named = @($policy.thirdParty | Where-Object { $_.name -ieq $name })
    if ($named.Count -gt 0) {
        $match = @($named | Where-Object { $_.sha256.ToLowerInvariant() -eq $hash })
        if ($match.Count -eq 0) {
            $allowed = ($named | ForEach-Object { $_.sha256 }) -join ', '
            throw "Third-party binary hash mismatch for $name ($hash); expected one of: $allowed"
        }
        if ($match.Count -gt 1) { throw "Ambiguous binary policy entry for $name ($hash)" }
        return [PSCustomObject]@{ Role = 'third-party'; Action = $match[0].signature; Entry = $match[0]; Sha256 = $hash }
    }
    $derived = @($policy.projectDerived | Where-Object { $_.name -ieq $name })
    if ($derived.Count -gt 0) {
        if (-not (Test-CfwBinarySizeBound -Length $item.Length -Entry $derived[0])) {
            throw "Project-derived binary fails its manifest size bound: $Path ($($item.Length) bytes)"
        }
        $upstream = @($derived[0].upstreamHashes | Where-Object { $_.sha256.ToLowerInvariant() -eq $hash })
        if ($upstream.Count -eq 1) {
            return [PSCustomObject]@{ Role = 'project-derived'; Action = 'sign'; Entry = $derived[0]; Sha256 = $hash; Evidence = "upstream hash ($($upstream[0].arch))" }
        }
        if (Test-CfwProjectProvenance -Path $Path -Entry $derived[0] -Hash $hash) {
            return [PSCustomObject]@{ Role = 'project-derived'; Action = 'sign'; Entry = $derived[0]; Sha256 = $hash; Evidence = 'branding provenance record' }
        }
        throw "Project-derived binary $name has neither a pinned upstream hash nor a valid branding provenance record ($Path); refusing to sign."
    }
    foreach ($pattern in @($policy.firstPartyPatterns)) {
        $text = if ($pattern -is [string]) { $pattern } else { [string]$pattern.pattern }
        if ($name -like $text) {
            $entry = if ($pattern -is [string]) { $null } else { $pattern }
            if (-not (Test-CfwBinarySizeBound -Length $item.Length -Entry $entry)) {
                throw "First-party binary fails its manifest size bound for pattern '$text': $Path ($($item.Length) bytes)"
            }
            return [PSCustomObject]@{ Role = 'first-party'; Action = 'sign'; Entry = $null; Sha256 = $hash; Evidence = 'filename pattern + size bound' }
        }
    }
    throw "Unknown binary is not permitted by binary policy: $Path"
}

function Assert-CfwThirdPartySignature {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)]$Decision)
    $entry = $Decision.Entry
    if ($Decision.Action -eq 'hash-only') {
        Write-Host "Third-party hash-only binary verified (signature untouched): $([IO.Path]::GetFileName($Path)) $($Decision.Sha256)"
        return
    }
    if ($Decision.Action -ne 'preserve') { throw "Unknown third-party signature action '$($Decision.Action)' for $($entry.id)" }
    if (-not $entry.signers -or @($entry.signers).Count -eq 0) { throw "No approved signer identity configured for $($entry.id)" }
    $sig = Get-AuthenticodeSignature -LiteralPath $Path
    if ([string]$sig.Status -ne 'Valid' -or -not $sig.SignerCertificate) {
        throw "Third-party binary must retain a valid upstream signature: $Path ($($sig.Status))"
    }
    $thumb = $sig.SignerCertificate.Thumbprint.ToUpperInvariant()
    $subject = [string]$sig.SignerCertificate.Subject
    foreach ($signer in @($entry.signers)) {
        if ($signer.thumbprint.ToUpperInvariant() -eq $thumb -and $subject.StartsWith([string]$signer.subject, [StringComparison]::OrdinalIgnoreCase)) {
            Write-Host "Third-party signature verified: $([IO.Path]::GetFileName($Path)) [$subject]"
            return
        }
    }
    throw "Third-party binary signer is not approved for $($entry.id): $Path ($subject / $thumb)"
}

function Assert-CfwBinaryPolicy {
    param([Parameter(Mandatory)][string]$Path)
    $decision = Get-CfwBinaryDecision -Path $Path
    if ($decision.Role -eq 'third-party') {
        Assert-CfwThirdPartySignature -Path $Path -Decision $decision
        return $decision
    }
    if ($decision.Role -in @('first-party', 'project-derived')) {
        $sig = Get-AuthenticodeSignature -LiteralPath $Path
        if ([string]$sig.Status -eq 'Valid' -and -not (Test-CfwSignatureAllowed $sig)) {
            throw "First-party binary is signed by an unapproved identity: $Path ($($sig.SignerCertificate.Subject))"
        }
    }
    return $decision
}

function Assert-CfwPolicyThirdPartyFilesInBundle {
    param([Parameter(Mandatory)][string]$Bundle, [switch]$RequireAll)
    $policy = Get-CfwBinaryPolicy
    $files = @(Get-ChildItem -LiteralPath $Bundle -Recurse -File)
    $byName = @{}
    foreach ($entry in @($policy.thirdParty)) {
        $key = $entry.name.ToLowerInvariant()
        if (-not $byName.ContainsKey($key)) { $byName[$key] = [System.Collections.Generic.List[object]]::new() }
        $byName[$key].Add($entry)
    }
    foreach ($key in $byName.Keys) {
        $entries = $byName[$key]
        $foundFiles = @($files | Where-Object { $_.Name.ToLowerInvariant() -eq $key })
        if ($foundFiles.Count -eq 0) {
            if ($RequireAll) { throw "Required third-party file missing from bundle: $($entries[0].name)" }
            continue
        }
        $allowed = @($entries | ForEach-Object { $_.sha256.ToLowerInvariant() })
        foreach ($file in $foundFiles) {
            $hash = Get-CfwBinarySha256 -Path $file.FullName
            if ($allowed -notcontains $hash) {
                throw "Third-party binary hash mismatch for $($file.FullName): $hash (expected: $($allowed -join ', '))"
            }
        }
    }
}

# Bypass records: whenever a release output leaves the pipeline without the full policy
# signature set (explicit -SkipSign, cloud backend skipping scripts/catalogs, or missing
# certificate in a maintenance run), a machine-readable SIGNING-BYPASS.json is written next
# to the output listing exactly which files are unsigned and why. Consumed by
# tools/verify-binary-policy.ps1 and release gates so a bypass can never be silent.
function Write-CfwSigningBypass {
    param(
        [Parameter(Mandatory)][string]$Directory,
        [Parameter(Mandatory)][string]$Reason,
        [string[]]$Files,
        [string]$Warning
    )
    $recordPath = Join-Path $Directory 'SIGNING-BYPASS.json'
    $entries = @()
    if (Test-Path -LiteralPath $recordPath -PathType Leaf) {
        try { $existing = Get-Content -LiteralPath $recordPath -Raw | ConvertFrom-Json } catch { $existing = $null }
        if ($existing -and $existing.entries) { $entries = @($existing.entries) }
    }
    foreach ($f in @($Files)) {
        if (-not $f -or -not (Test-Path -LiteralPath $f -PathType Leaf)) { continue }
        $item = Get-Item -LiteralPath $f
        $entries += [PSCustomObject]@{
            file   = $item.FullName
            sha256 = (Get-CfwBinarySha256 -Path $item.FullName)
        }
    }
    $record = [PSCustomObject]@{
        schema      = 1
        warning     = $Warning
        reason      = $Reason
        recordedUtc = (Get-Date).ToUniversalTime().ToString('o')
        host        = $env:COMPUTERNAME
        entries     = $entries
    }
    $json = ConvertTo-Json -InputObject $record -Depth 5
    [IO.File]::WriteAllText($recordPath, $json + [Environment]::NewLine)
    Write-Warning "Signing bypass recorded in $recordPath (reason: $Reason, $($entries.Count) unsigned file(s))."
    return $recordPath
}
