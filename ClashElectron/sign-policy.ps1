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

# Audited external binaries (rcedit-x64.exe, go-tun2socks.exe, etc.) are controlled by
# tools/binary-policy.json instead of a blanket skip list.
$CfwSignSkipList = @()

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

# Check whether a PE file carries a valid, timestamped signature from an allowlisted
# project certificate either as its primary signature or as a nested (/as) signature.
function Test-CfwHasApprovedNestedSignature {
    param([Parameter(Mandatory)][string]$Path)
    $sig = Get-AuthenticodeSignature -LiteralPath $Path
    if (Test-CfwSignatureAllowed $sig) { return $true }
    $tool = Get-CfwSignTool
    if (-not $tool) { return $false }
    $out = (& $tool verify /pa /all /v $Path 2>&1 | Out-String)
    if ($LASTEXITCODE -ne 0) { return $false }
    $allowlist = Get-CfwSignAllowlist
    $blocks = $out -split '(?=Signature Index:)'
    foreach ($block in $blocks) {
        if ($block -notmatch 'The signature is timestamped') { continue }
        foreach ($thumb in $allowlist) {
            if ($block -match ("SHA1 hash:\s*" + [regex]::Escape($thumb))) {
                return $true
            }
        }
    }
    return $false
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
        [string]$ExpectedSha256,
        [switch]$Append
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
            $signArgs = @('sign')
            if ($Append) { $signArgs += '/as' }
            $signArgs += @('/sha1', $id) + $store + @('/fd', 'SHA256', '/tr', $CfwSignTimestampUrls[0], '/td', 'SHA256')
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
        $match = @($named | Where-Object { $_.sha256 -eq '*' -or $_.sha256.ToLowerInvariant() -eq $hash })
        if ($match.Count -eq 0) {
            $svEntries = @($named | Where-Object { $_.signature -eq 'sign-verified' })
            if ($svEntries.Count -gt 0 -and (Test-CfwSignatureAllowed (Get-AuthenticodeSignature -LiteralPath $Path))) {
                return [PSCustomObject]@{ Role = 'project-derived'; Action = 'sign'; Entry = $svEntries[0]; Sha256 = $hash; Evidence = 'already signed by approved project cert' }
            }
            $asEntries = @($named | Where-Object { $_.signature -eq 'append-sign' })
            if ($asEntries.Count -gt 0 -and (Test-CfwHasApprovedNestedSignature -Path $Path)) {
                return [PSCustomObject]@{ Role = 'project-derived'; Action = 'append-sign'; Entry = $asEntries[0]; Sha256 = $hash; Evidence = 'already dual-signed by approved project cert' }
            }
            $allowed = ($named | ForEach-Object { $_.sha256 }) -join ', '
            throw "Third-party binary hash mismatch for $name ($hash); expected one of: $allowed"
        }
        if ($match.Count -gt 1) { throw "Ambiguous binary policy entry for $name ($hash)" }
        if ($match[0].signature -eq 'sign-verified') {
            return [PSCustomObject]@{ Role = 'project-derived'; Action = 'sign'; Entry = $match[0]; Sha256 = $hash; Evidence = 'verified upstream hash (preship sign)' }
        }
        if ($match[0].signature -eq 'append-sign') {
            return [PSCustomObject]@{ Role = 'project-derived'; Action = 'append-sign'; Entry = $match[0]; Sha256 = $hash; Evidence = 'verified upstream hash (preship dual-sign)' }
        }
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
    if ($Decision.Action -notin @('preserve', 'append-sign')) { throw "Unknown third-party signature action '$($Decision.Action)' for $($entry.id)" }
    if (-not $entry.signers -or @($entry.signers).Count -eq 0) { throw "No approved signer identity configured for $($entry.id)" }
    $sig = Get-AuthenticodeSignature -LiteralPath $Path
    if ([string]$sig.Status -ne 'Valid' -or -not $sig.SignerCertificate) {
        throw "Third-party binary must retain a valid upstream signature: $Path ($($sig.Status))"
    }
    $thumb = $sig.SignerCertificate.Thumbprint.ToUpperInvariant()
    $subject = [string]$sig.SignerCertificate.Subject
    foreach ($signer in @($entry.signers)) {
        $thumbOk = (-not $signer.thumbprint) -or ($signer.thumbprint -eq '*') -or ($signer.thumbprint.ToUpperInvariant() -eq $thumb)
        if ($thumbOk -and $subject.StartsWith([string]$signer.subject, [StringComparison]::OrdinalIgnoreCase)) {
            Write-Host "Third-party signature verified: $([IO.Path]::GetFileName($Path)) [$subject]"
            return
        }
    }
    throw "Third-party binary signer is not approved for $($entry.id): $Path ($subject / $thumb)"
}

function Assert-CfwBinaryPolicy {
    param([Parameter(Mandatory)][string]$Path)
    $decision = Get-CfwBinaryDecision -Path $Path
    if ($decision.Role -eq 'third-party' -or $decision.Action -eq 'append-sign') {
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
        if ($allowed -contains '*') { continue }
        $preshipSigned = @($entries | Where-Object { $_.signature -in @('sign-verified', 'append-sign') })
        if ($preshipSigned.Count -gt 0) { continue }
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




# SIG # Begin signature block
# MIInVAYJKoZIhvcNAQcCoIInRTCCJ0ECAQExDzANBglghkgBZQMEAgEFADB5Bgor
# BgEEAYI3AgEEoGswaTA0BgorBgEEAYI3AgEeMCYCAwEAAAQQH8w7YFlLCE63JNLG
# KX7zUQIBAAIBAAIBAAIBAAIBADAxMA0GCWCGSAFlAwQCAQUABCDl6Sb/KW8QeC/f
# mX7O4DFD8npX8lM4dYsmclD4kMrq46CCIAgwggXJMIIEsaADAgECAhAbtY8lKt8j
# AEkoya49fu0nMA0GCSqGSIb3DQEBDAUAMH4xCzAJBgNVBAYTAlBMMSIwIAYDVQQK
# ExlVbml6ZXRvIFRlY2hub2xvZ2llcyBTLkEuMScwJQYDVQQLEx5DZXJ0dW0gQ2Vy
# dGlmaWNhdGlvbiBBdXRob3JpdHkxIjAgBgNVBAMTGUNlcnR1bSBUcnVzdGVkIE5l
# dHdvcmsgQ0EwHhcNMjEwNTMxMDY0MzA2WhcNMjkwOTE3MDY0MzA2WjCBgDELMAkG
# A1UEBhMCUEwxIjAgBgNVBAoTGVVuaXpldG8gVGVjaG5vbG9naWVzIFMuQS4xJzAl
# BgNVBAsTHkNlcnR1bSBDZXJ0aWZpY2F0aW9uIEF1dGhvcml0eTEkMCIGA1UEAxMb
# Q2VydHVtIFRydXN0ZWQgTmV0d29yayBDQSAyMIICIjANBgkqhkiG9w0BAQEFAAOC
# Ag8AMIICCgKCAgEAvfl4+ObVgAxknYYblmRnPyI6HnUBfe/7XGeMycxca6mR5rlC
# 5SBLm9qbe7mZXdmbgEvXhEArJ9PoujC7Pgkap0mV7ytAJMKXx6fumyXvqAoAl4Va
# qp3cKcniNQfrcE1K1sGzVrihQTib0fsxf4/gX+GxPw+OFklg1waNGPmqJhCrKtPQ
# 0WeNG0a+RzDVLnLRxWPa52N5RH5LYySJhi40PylMUosqp8DikSiJucBb+R3Z5yet
# /5oCl8HGUJKbAiy9qbk0WQq/hEr/3/6zn+vZnuCYI+yma3cWKtvMrTscpIfcRnNe
# GWJoRVfkkIJCu0LW8GHgwaM9ZqNd9BjuiMmNF0UpmTJ1AjHuKSbIawLmtWJFfzcV
# WiNoidQ+3k4nsPBADLxNF8tNorMe0AZa3faTz1d1mfX6hhpneLO/lv403L3nUlbl
# s+V1e9dBkQXcXWnjlQ1DufyDljmVe2yAWk8TcsbXfSl6RLpSpCrVQUYJIP4ioLZb
# MI28iQzV13D4h1L92u+sUS4Hs07+0AnacO+Y+lbmbdu1V0vc5SwlFcieLnhO+Nqc
# noYsylfzGuXIkosagpZ6w7xQEmnYDlpGizrrJvojybawgb5CAKT41v4wLsfSRvbl
# jnX98sy50IdbzAYQYLuDNbdeZ95H7JlI8aShFf6tjGKOOVVPORa5sWOd/7cCAwEA
# AaOCAT4wggE6MA8GA1UdEwEB/wQFMAMBAf8wHQYDVR0OBBYEFLahVDkCw6A/joq8
# +tT4HKbROg79MB8GA1UdIwQYMBaAFAh2zcsH/yT2xc3tu5C84oQ3RnX3MA4GA1Ud
# DwEB/wQEAwIBBjAvBgNVHR8EKDAmMCSgIqAghh5odHRwOi8vY3JsLmNlcnR1bS5w
# bC9jdG5jYS5jcmwwawYIKwYBBQUHAQEEXzBdMCgGCCsGAQUFBzABhhxodHRwOi8v
# c3ViY2Eub2NzcC1jZXJ0dW0uY29tMDEGCCsGAQUFBzAChiVodHRwOi8vcmVwb3Np
# dG9yeS5jZXJ0dW0ucGwvY3RuY2EuY2VyMDkGA1UdIAQyMDAwLgYEVR0gADAmMCQG
# CCsGAQUFBwIBFhhodHRwOi8vd3d3LmNlcnR1bS5wbC9DUFMwDQYJKoZIhvcNAQEM
# BQADggEBAFHCoVgWIhCL/IYx1MIy01z4S6Ivaj5N+KsIHu3V6PrnCA3st8YeDrJ1
# BXqxC/rXdGoABh+kzqrya33YEcARCNQOTWHFOqj6seHjmOriY/1B9ZN9DbxdkjuR
# mmW60F9MvkyNaAMQFtXx0ASKhTP5N+dbLiZpQjy6zbzUeulNndrnQ/tjUoCFBMQl
# lVXwfqefAcVbKPjgzoZwpic7Ofs4LphTZSJ1Ldf23SIikZbr3WjtP6MZl9M7JYjs
# NhI9qX7OAo0FmpKnJ25FspxihjcNpDOO16hO0EoXQ0zF8ads0h5YbBRRfopUofbv
# n3l6XYGaFpAP4bvxSgD5+d2+7arszgowggY3MIIEH6ADAgECAhA37gf31IWd86D4
# R6bxgRoSMA0GCSqGSIb3DQEBCwUAMFYxCzAJBgNVBAYTAlBMMSEwHwYDVQQKExhB
# c3NlY28gRGF0YSBTeXN0ZW1zIFMuQS4xJDAiBgNVBAMTG0NlcnR1bSBDb2RlIFNp
# Z25pbmcgMjAyMSBDQTAeFw0yNjEyMTMwNjQ3MjNaFw0yNzEyMTMwNjQ3MjJaMF0x
# CzAJBgNVBAYTAkNOMREwDwYDVQQIDAhTaGFuZ2hhaTERMA8GA1UEBwwIU2hhbmdo
# YWkxEzARBgNVBAoMCkNIRU4gSklBUUkxEzARBgNVBAMMCkNIRU4gSklBUUkwggGi
# MA0GCSqGSIb3DQEBAQUAA4IBjwAwggGKAoIBgQDUmvf9KSVSduqhnGsXwIkvFo9D
# nzHEjrtAygHoArTQpVTIaGtxSaOYB+8n9F6Ufx3Aw1DPMb9QJ0mvyDmz8Uqs9zuN
# ddpaSrAVZgdDFelR+IaSK7/EcnW9Mcg7bzCugglitekjuC/xeJfo/8HHelPMcIJd
# HP3dgEjOBAHm5rvpfaZl3ytxEN2RjfV+wWV8HIv6qq410V7kaGANvqRWv3aEPwnc
# G53j7edGqHvv1fAqovLqkfkxERpwazwPyymRxUXo/Xa9TTYLJhgmbWYLJIMu6ocB
# jzWpzkbmLbFev9Bzb71vYdcN7SczOU7vRfMVZcCE9UyE/vqeFHTrsMVNvbv9be/9
# 8wE2U8UPWjQUsRHIoHgeeAgdsFxBpdn6DDajoZ6YtNksP0QPkcmqIV0lZjjpD2aL
# N0/klpI/e7P9eXabfxkkI2POj9X6OmSNYFoMSCtPnBf5ojl+rUWJSBZk6zXVGAQ7
# lxVUJMhD4oQvn8wXM7cUiznrimGB6ZZv4w9g41MCAwEAAaOCAXgwggF0MAwGA1Ud
# EwEB/wQCMAAwPQYDVR0fBDYwNDAyoDCgLoYsaHR0cDovL2Njc2NhMjAyMS5jcmwu
# Y2VydHVtLnBsL2Njc2NhMjAyMS5jcmwwcwYIKwYBBQUHAQEEZzBlMCwGCCsGAQUF
# BzABhiBodHRwOi8vY2NzY2EyMDIxLm9jc3AtY2VydHVtLmNvbTA1BggrBgEFBQcw
# AoYpaHR0cDovL3JlcG9zaXRvcnkuY2VydHVtLnBsL2Njc2NhMjAyMS5jZXIwHwYD
# VR0jBBgwFoAU3XRdTADbe5+gdMqxbvc8wDLAcM0wHQYDVR0OBBYEFEmYWEQoJPM7
# hRZDH6oB6zD8WIRyMEsGA1UdIAREMEIwCAYGZ4EMAQQBMDYGCyqEaAGG9ncCBQEE
# MCcwJQYIKwYBBQUHAgEWGWh0dHBzOi8vd3d3LmNlcnR1bS5wbC9DUFMwEwYDVR0l
# BAwwCgYIKwYBBQUHAwMwDgYDVR0PAQH/BAQDAgeAMA0GCSqGSIb3DQEBCwUAA4IC
# AQBw64cOChhXlfJdAYvbd8dH6cBC+sgivV4bEez/qmpg/JIZN8HFn/8H2ZUkcxm2
# +Hkxe1lgtmAUor647UFnxAuSc07kxlvBCmgEbNsqzzNwwzVN4aehrAk+IiMFNIkq
# KdZx7RGKdPwsz29nceC87Ru+gFNUU+ycourPgCTwAc6HXA18DDS+6vs2Rw1+4IpZ
# CVk9pwm2cutGapvMrIeMrsIdzMrUF2tA/tRHrDXRBRSwz/1Of61uvEZh/fmnI8vv
# GsKaNop2YL8lFfUMRF0b3GnQ3b+1Wh3LohLGj2K+7HbUacS+ezPDOcQhOorPJXXJ
# juTemOBjZKUqHUctZkeJWp/XRf13a+GG7pscNex0QCOvnhtAFprWLtL400M1wgxR
# hUvlyf+ME+nTt34eqol9Zxs25tvWN36RLSUr4YD67yiWUankQ2A1+vOEd3qtZwOk
# C21n3GLzpr7D5NNxiE0EY1kZMbwOJixDNFmrfxpoVEgo7VdZEt3UWgpu9yUhwrjU
# 6jQEATTh9gXLZwUuJRZjmvamOVyAushLwh6tzo5KQVRu7E2XwoO6/QH23iBZcQ3N
# vqdjbd7YaYWdgSOVKMdEkWR9XJFRUU9SXG1SDx7O/vhuAFGTS6RSADYEChGo7AH3
# KN+CAQnCfu0yTp4hf9WFjmVpbLUwsjXRCJkZf9ryN2J/JTCCBoIwggRqoAMCAQIC
# ECjwd8EcNr3+X3QyR3AnLgMwDQYJKoZIhvcNAQEMBQAwVjELMAkGA1UEBhMCUEwx
# ITAfBgNVBAoTGEFzc2VjbyBEYXRhIFN5c3RlbXMgUy5BLjEkMCIGA1UEAxMbQ2Vy
# dHVtIFRpbWVzdGFtcGluZyAyMDIxIENBMB4XDTI2MDMxMTA3MzQ1NFoXDTM2MDIy
# NzA3MzQ1NFowUDELMAkGA1UEBhMCUEwxITAfBgNVBAoMGEFzc2VjbyBEYXRhIFN5
# c3RlbXMgUy5BLjEeMBwGA1UEAwwVQ2VydHVtIFRpbWVzdGFtcCAyMDI2MIICIjAN
# BgkqhkiG9w0BAQEFAAOCAg8AMIICCgKCAgEAuL3N8HD7EjXaGLYX241AE05JORMi
# LXd+6HcOJbJsjnf3ZsF8nDq07vMOztSo/+t6NV/jEVNTdc04+y44WQ/lI8WydbCf
# dUkv42E2Gy66O9ixC1pCe82jXCTjqt5ODCzUvw4UR0prGDKpPjM5DHzWYvA1lKpc
# 1T1Gtv2gAlYkXgzJ3P4LV5u7QPT6+Aze2oBDxNTbTd+qAoI+oh0eWhoWof17JH7y
# 2embLaGec3n1k62ay4d5HB/mJM6GWF/R3+qqq4s5IgY+AZUvUePlcFSjHY4Tu1BG
# v6X/HE1svo67AE7gBrYRu7FiDftyle/mLb+VMvg0BIH925/1bh+MDdGj4Y/5sLni
# fY5iIzcKrzP3Z6PHwXkdY7Z7j/vl4L3kH20zD96rvXT0YPJbb7a63kGfSjwxclMR
# GTLKy1ZupydSSiYD3up+IMLC+la44x19M6Sxd71L7EPE4loJuLJOK+A+6XFxP619
# BNFcGvlTC0+9z4g2dp84SKXNUcDXW2/6kdzKWvLEFzTxxSKF/+22qRlLRubHdXFB
# rLy6iFpOnT/8QID29gZbnVIp0kwmFe8rIh0EvLxZg1yFO3zJEhO/0B3GD0moa6OH
# 5Oc/VtbdpCMW2USXtLOA14jw5UD8IkBZZS5FPcC71Og6kfL9+WuuSeE3iF4TDv/o
# gsy/gdKyPRhnii0CAwEAAaOCAVAwggFMMHUGCCsGAQUFBwEBBGkwZzA7BggrBgEF
# BQcwAoYvaHR0cDovL3N1YmNhLnJlcG9zaXRvcnkuY2VydHVtLnBsL2N0c2NhMjAy
# MS5jZXIwKAYIKwYBBQUHMAGGHGh0dHA6Ly9zdWJjYS5vY3NwLWNlcnR1bS5jb20w
# HwYDVR0jBBgwFoAUvlQCL79AbHNDzqwJJU6eQ0Qa7uAwDAYDVR0TAQH/BAIwADA5
# BgNVHR8EMjAwMC6gLKAqhihodHRwOi8vc3ViY2EuY3JsLmNlcnR1bS5wbC9jdHNj
# YTIwMjEuY3JsMBYGA1UdJQEB/wQMMAoGCCsGAQUFBwMIMA4GA1UdDwEB/wQEAwIH
# gDAiBgNVHSAEGzAZMAgGBmeBDAEEAjANBgsqhGgBhvZ3AgUBCzAdBgNVHQ4EFgQU
# IzlqKKuaEqekp/If+UWav43+ggMwDQYJKoZIhvcNAQEMBQADggIBAGb+k5usC95O
# pgU8JK2HE1XAEdNbhN+4FBjYoYJ0yUfoAuNU9h/ZcBE0YxNdJxHQlDb9zYvEumgc
# eFHDEV/d33fcOEVLXrmtiPqI9JAqbjWtz0AylMKMx2ZqLVor2jzvSk7NPMtGFYVU
# jGb7lB/63hXnPXi0+hSwBZ19EoPVnO/N97kAeUT2vE5lwZE6JQvGzcR1/tknxFkj
# SPMP2O6PagRfZdLsFUq40IrVbSHWaNqm/TbzKqjxS1mHn/UhvjxjKnzwENhKGHk9
# IZRS5Lm1hdV9x24g8F7c901NhFh1PlU3GTAuCMzMhyv/pIfZ96MUkOOcLGO9cu5q
# sSsmD8h0j6Fd0YgENU4a/XOuQXiS2hC8VkinkMgBiHQbDJSFzzuqqflRphOPb6LK
# IENI2HtoYKuS4CeqDtCHt+uFf5CEwZ4n1Kkumcbvqo3zmEvKO9hHqBFiItOPwbh/
# GOpXjTT9u4/DSsGj3IlnKr/xwZ0I4s85h/2ql59Nytkp472mD5QkfHxQAFtpOqLN
# HGbyxRITJxxwIIWEiK3cAj/fAa5I4AN6IDrvo1xDv52w/Thi/O903ulNk3KDrvZa
# kEMl2DR4i0eXjKia814g5aHWqzhCo5bpMjw5yyLi5INMuivEtQOcFPApDPOnF3Vh
# Ry0SBGHfZHQn0WQWR4Su4lT3hGWMWvW4MIIGuTCCBKGgAwIBAgIRAJmjgAomVTtl
# q9xuhKaz6jkwDQYJKoZIhvcNAQEMBQAwgYAxCzAJBgNVBAYTAlBMMSIwIAYDVQQK
# ExlVbml6ZXRvIFRlY2hub2xvZ2llcyBTLkEuMScwJQYDVQQLEx5DZXJ0dW0gQ2Vy
# dGlmaWNhdGlvbiBBdXRob3JpdHkxJDAiBgNVBAMTG0NlcnR1bSBUcnVzdGVkIE5l
# dHdvcmsgQ0EgMjAeFw0yMTA1MTkwNTMyMThaFw0zNjA1MTgwNTMyMThaMFYxCzAJ
# BgNVBAYTAlBMMSEwHwYDVQQKExhBc3NlY28gRGF0YSBTeXN0ZW1zIFMuQS4xJDAi
# BgNVBAMTG0NlcnR1bSBDb2RlIFNpZ25pbmcgMjAyMSBDQTCCAiIwDQYJKoZIhvcN
# AQEBBQADggIPADCCAgoCggIBAJ0jzwQwIzvBRiznM3M+Y116dbq+XE26vest+L7k
# 5n5TeJkgH4Cyk74IL9uP61olRsxsU/WBAElTMNQI/HsE0uCJ3VPLO1UufnY0qDHG
# 7yCnJOvoSNbIbMpT+Cci75scCx7UsKK1fcJo4TXetu4du2vEXa09Tx/bndCBfp47
# zJNsamzUyD7J1rcNxOw5g6FJg0ImIv7nCeNn3B6gZG28WAwe0mDqLrvU49chyKIc
# 7gvCjan3GH+2eP4mYJASflBTQ3HOs6JGdriSMVoD1lzBJobtYDF4L/GhlLEXWgrV
# Q9m0pW37KuwYqpY42grp/kSYE4BUQrbLgBMNKRvfhQPskDfZ/5GbTCyvlqPN+0OE
# DmYGKlVkOMenDO/xtMrMINRJS5SY+jWCi8PRHAVxO0xdx8m2bWL4/ZQ1dp0/JhUp
# HEpABMc3eKax8GI1F03mSJVV6o/nmmKqDE6TK34eTAgDiBuZJzeEPyR7rq30yOVw
# 2DvetlmWssewAhX+cnSaaBKMEj9O2GgYkPJ16Q5Da1APYO6n/6wpCm1qUOW6Ln1J
# 6tVImDyAB5Xs3+JriasaiJ7P5KpXeiVV/HIsW3ej85A6cGaOEpQA2gotiUqZSkoQ
# UjQ9+hPxDVb/Lqz0tMjp6RuLSKARsVQgETwoNQZ8jCeKwSQHDkpwFndfCceZ/OfC
# UqjxAgMBAAGjggFVMIIBUTAPBgNVHRMBAf8EBTADAQH/MB0GA1UdDgQWBBTddF1M
# ANt7n6B0yrFu9zzAMsBwzTAfBgNVHSMEGDAWgBS2oVQ5AsOgP46KvPrU+Bym0ToO
# /TAOBgNVHQ8BAf8EBAMCAQYwEwYDVR0lBAwwCgYIKwYBBQUHAwMwMAYDVR0fBCkw
# JzAloCOgIYYfaHR0cDovL2NybC5jZXJ0dW0ucGwvY3RuY2EyLmNybDBsBggrBgEF
# BQcBAQRgMF4wKAYIKwYBBQUHMAGGHGh0dHA6Ly9zdWJjYS5vY3NwLWNlcnR1bS5j
# b20wMgYIKwYBBQUHMAKGJmh0dHA6Ly9yZXBvc2l0b3J5LmNlcnR1bS5wbC9jdG5j
# YTIuY2VyMDkGA1UdIAQyMDAwLgYEVR0gADAmMCQGCCsGAQUFBwIBFhhodHRwOi8v
# d3d3LmNlcnR1bS5wbC9DUFMwDQYJKoZIhvcNAQEMBQADggIBAHWIWA/lj1AomlOf
# EOxD/PQ7bcmahmJ9l0Q4SZC+j/v09CD2csX8Yl7pmJQETIMEcy0VErSZePdC/eAv
# Sxhd7488x/Cat4ke+AUZZDtfCd8yHZgikGuS8mePCHyAiU2VSXgoQ1MrkMuqxg8S
# 1FALDtHqnizYS1bIMOv8znyJjZQESp9RT+6NH024/IqTRsRwSLrYkbFq4VjNn/KV
# 3Xd8dpmyQiirZdrONoPSlCRxCIi54vQcqKiFLpeBm5S0IoDtLoIe21kSw5tAnWPa
# zS6sgN2oXvFpcVVpMcq0C4x/CLSNe0XckmmGsl9z4UUguAJtf+5gE8GVsEg/ge3j
# HGTYaZ/MyfujE8hOmKBAUkVa7NMxRSB1EdPFpNIpEn/pSHuSL+kWN/2xQBJaDFPr
# 1AX0qLgkXmcEi6PFnaw5T17UdIInA58rTu3mefNuzUtse4AgYmxEmJDodf8NbVcU
# 6VdjWtz0e58WFZT7tST6EWQmx/OoHPelE77lojq7lpsjhDCzhhp4kfsfszxf9g2h
# oCtltXhCX6NqsqwTT7xe8LgMkH4hVy8L1h2pqGLT2aNCx7h/F95/QvsTeGGjY7ds
# sMzq/rSshFQKLZ8lPb8hFTmiGDJNyHga5hZ59IGynk08mHhBFM/0MLeBzlAQq1ut
# NjQprztZ5vv/NJy8ua9AGbwkMWkOMIIGuTCCBKGgAwIBAgIRAOf/acc7Nc5LkSbY
# dHxopYcwDQYJKoZIhvcNAQEMBQAwgYAxCzAJBgNVBAYTAlBMMSIwIAYDVQQKExlV
# bml6ZXRvIFRlY2hub2xvZ2llcyBTLkEuMScwJQYDVQQLEx5DZXJ0dW0gQ2VydGlm
# aWNhdGlvbiBBdXRob3JpdHkxJDAiBgNVBAMTG0NlcnR1bSBUcnVzdGVkIE5ldHdv
# cmsgQ0EgMjAeFw0yMTA1MTkwNTMyMDdaFw0zNjA1MTgwNTMyMDdaMFYxCzAJBgNV
# BAYTAlBMMSEwHwYDVQQKExhBc3NlY28gRGF0YSBTeXN0ZW1zIFMuQS4xJDAiBgNV
# BAMTG0NlcnR1bSBUaW1lc3RhbXBpbmcgMjAyMSBDQTCCAiIwDQYJKoZIhvcNAQEB
# BQADggIPADCCAgoCggIBAOkSHwQ17bldesWmlUG+imV/TnfRbSV102aO2/hhKH9/
# t4NAoVoipzu0ePujH67y8iwlmWuhqRR4xLeLdPxolEL55CzgUXQaq+Qzr5Zk7ySb
# Nl/GZloFiYwuzwWS2AVgLPLCZd5DV8QTF+V57Y6lsdWTrrl5dEeMfsxhkjM2eOXa
# bwfLy6UH2ZHzAv9bS/SmMo1PobSx+vHWST7c4aiwVRvvJY2dWRYpTipLEu/XqQnq
# hUngFJtnjExqTokt4HyzOsr2/AYOm8YOcoJQxgvc26+LAfXHiBkbQkBdTfHak4DP
# 3UlYolICZHL+XSzSXlsRgqiWD4MypWGU4A13xiHmaRBZowS8FET+QAbMiqBaHDM3
# Y6wohW07yZ/mw9ZKu/KmVIAEBhrXesxifPB+DTyeWNkeCGq4IlgJr/Ecr1px6/1Q
# Ptj66yvXl3uauzPPGEXUk6vUym6nZyE1IGXI45uGVI7XqvCt99WuD9LNop9Kd1Lm
# zBGGvxucOo0lj1M3IRi8FimAX3krunSDguC5HgD75nWcUgdZVjm/R81VmaDPEP25
# Wj+C1reicY5CPckLGBjHQqsJe7jJz1CJXBMUtZs10cVKMEK3n/xD2ku5GFWhx0K6
# eFwe50xLUIZD9GfT7s/5/MyBZ1Ep8Q6H+GMuudDwF0mJitk3G8g6EzZprfMQMc3D
# AgMBAAGjggFVMIIBUTAPBgNVHRMBAf8EBTADAQH/MB0GA1UdDgQWBBS+VAIvv0Bs
# c0POrAklTp5DRBru4DAfBgNVHSMEGDAWgBS2oVQ5AsOgP46KvPrU+Bym0ToO/TAO
# BgNVHQ8BAf8EBAMCAQYwEwYDVR0lBAwwCgYIKwYBBQUHAwgwMAYDVR0fBCkwJzAl
# oCOgIYYfaHR0cDovL2NybC5jZXJ0dW0ucGwvY3RuY2EyLmNybDBsBggrBgEFBQcB
# AQRgMF4wKAYIKwYBBQUHMAGGHGh0dHA6Ly9zdWJjYS5vY3NwLWNlcnR1bS5jb20w
# MgYIKwYBBQUHMAKGJmh0dHA6Ly9yZXBvc2l0b3J5LmNlcnR1bS5wbC9jdG5jYTIu
# Y2VyMDkGA1UdIAQyMDAwLgYEVR0gADAmMCQGCCsGAQUFBwIBFhhodHRwOi8vd3d3
# LmNlcnR1bS5wbC9DUFMwDQYJKoZIhvcNAQEMBQADggIBALiTWXfJTBX9lAcIoKd6
# oCzwQZOfARQkt0OmiQ390yEqMrStHmpfycggfPGlBHdMDDYhHDVTGyvY+WIbdsIW
# pJ1BNRt9pOrpXe8HMR5sOu71AWOqUqfEIXaHWOEs0UWmVs8mJb4lKclOHV8oSoR0
# p3GCX2tVO+XF8Qnt7E6fbkwZt3/AY/C5KYzFElU7TCeqBLuSagmM0X3Op56EVIMM
# /xlWRaDgRna0hLQze5mYHJGv7UuTCOO3wC1bzeZWdlPJOw5v4U1/AljsNLgWZaGR
# FuBwdF62t6hOKs86v+jPIMqFPwxNJN/ou22DqzpP+7TyYNbDocrThlEN9D2xvvtB
# XyYqA7jhYY/fW9edUqhZUmkUGM++Mvz9lyT/nBdfaKqM5otK0U5H8hCSL4SGfjOV
# yBWbbZlUIE8X6XycDBRRKEK0q5JTsaZksoKabFAyRKJYgtObwS1UPoDGcmGirwSe
# GMQTJSh+WR5EXZaEWJVA6ZZPBlGvjgjFYaQ0kLq1OitbmuXZmX7Z70ks9h/elK0A
# 8wOg8oiNVd3o1bb59ms1QF4OjZ45rkWfsGuz8ctB9/leCuKzkx5Rt1WAOsXy7E7p
# ws+9k+jrePrZKw2DnmlNaT19QgX2I+hFtvhC6uOhj/CgjVEA4q1i1OJzpoAmre7z
# dEg+kZcFIkrDHgokA5mcIMK1MYIGojCCBp4CAQEwajBWMQswCQYDVQQGEwJQTDEh
# MB8GA1UEChMYQXNzZWNvIERhdGEgU3lzdGVtcyBTLkEuMSQwIgYDVQQDExtDZXJ0
# dW0gQ29kZSBTaWduaW5nIDIwMjEgQ0ECEDfuB/fUhZ3zoPhHpvGBGhIwDQYJYIZI
# AWUDBAIBBQCggYQwGAYKKwYBBAGCNwIBDDEKMAigAoAAoQKAADAZBgkqhkiG9w0B
# CQMxDAYKKwYBBAGCNwIBBDAcBgorBgEEAYI3AgELMQ4wDAYKKwYBBAGCNwIBFTAv
# BgkqhkiG9w0BCQQxIgQgruamTDJ3jlIs+PqdGwPOSEuZcVxRV3svlMOpcHkz+3ww
# DQYJKoZIhvcNAQEBBQAEggGAgNvEpdkdKkqkM5egoIPKHmopSwo2LeJ6aw4n9af/
# NjKcaQr2aPwfg83sXtgChymCUr72mchssnRxC40OWYQ8fK+LwlvxUbeXOTSm3W+J
# HlnvQoWRYCjJ2CM4jWG2llort+AcNMU40lq8Yq3MjZHC6XqaP6EZZsrk0XXhCpu2
# wromUoV1Nrf4YL6Q8lDlZkXcXtDaYYLT3AXlPOmzT/VeP4JvTGtSxEnbb+qpK4P4
# tDMLZ64GKGHFLw1vPl7CD+3K/luUFyF+PUEgHtyQbowzcpb9f1SwGsY6NOre8tth
# iAKsd/UvW0mG6+SNK+CcRcNrD3xfqwHqUTNJBbJ3lPR8vZJ1QBTfAJ/ja2J97uhL
# Wy5Pss/ivZRlONpbZy+HXWgXKvUnpE2KL7oXt2g6h/m0bAZxxAYPP8kyyD6PIqSH
# DViXYRymBdwd8jP6j+wJtYr7yTr9Sqs0cVIz7NsEfUV1SZ8aQcLQJkJG+SNrOYj9
# YINJsGFsR9k1uG+booZv9+SeoYIEAjCCA/4GCSqGSIb3DQEJBjGCA+8wggPrAgEB
# MGowVjELMAkGA1UEBhMCUEwxITAfBgNVBAoTGEFzc2VjbyBEYXRhIFN5c3RlbXMg
# Uy5BLjEkMCIGA1UEAxMbQ2VydHVtIFRpbWVzdGFtcGluZyAyMDIxIENBAhAo8HfB
# HDa9/l90MkdwJy4DMA0GCWCGSAFlAwQCAgUAoIIBVjAaBgkqhkiG9w0BCQMxDQYL
# KoZIhvcNAQkQAQQwHAYJKoZIhvcNAQkFMQ8XDTI3MDEwMjA2MTIwOVowNwYLKoZI
# hvcNAQkQAi8xKDAmMCQwIgQghb6Q4QrSQ418ySi2r0iwmrIIF3zs+LASbFjTkQUl
# xDwwPwYJKoZIhvcNAQkEMTIEMEfiIdz339llvfa0uP4XEEhbs7oL4kKPvuLi5yCX
# Ch+hgRBPg7Q/pr6OWKYvglMUHTCBnwYLKoZIhvcNAQkQAgwxgY8wgYwwgYkwgYYE
# FFcUaEEMqFrzQk75FkpRNhD0042YMG4wWqRYMFYxCzAJBgNVBAYTAlBMMSEwHwYD
# VQQKExhBc3NlY28gRGF0YSBTeXN0ZW1zIFMuQS4xJDAiBgNVBAMTG0NlcnR1bSBU
# aW1lc3RhbXBpbmcgMjAyMSBDQQIQKPB3wRw2vf5fdDJHcCcuAzANBgkqhkiG9w0B
# AQEFAASCAgBGdff34spDJr1QgNSu0OeKpxtrOGXuaM6EvTzo+wRLsRzT4d7ockEO
# nof1fKK8TnWGPhTfTnJ/mWCPdmCpS1cqqj8mD1BziL6C1FRH7ZY0dvOR+iZ/QflD
# VTCDLREf63ACfpgou8NpCTRmt5eqzwJOO1/PkOnH7whKYEofzz2SFTDpxQMEZgO+
# yYgnPvwrzanVsqvpSDwkk90ugWAsJ5KOqOy8+4NM/X//DjOjnd0q5JGykdapG2YH
# a2cnWtt7corFzPR8Yw0e0z+mWCE1RWGdini1HD0Fz5rdTV82yH09EvonzrLrJdUo
# ytBVvqEdocv0yGpDs0RfHagpQ+3mQXbQJu77x34h7WbWlpecTDdKKZrIZaz9RJ3q
# /dI0LOEtIqdHkdk1BjzWJ3wyiWmA/f632Gz9XER3dIJ5lToSj91KBYqPcbNCye73
# 8Ja8lVx3c74lqzG/PqMT8WramfVjKb+fgXyHQWC4foAH6Jq+D2ihFs9KV8OrmwrH
# 9auqlKjlk6Rdjku9LcqTPiu+KwizczoHFb8JNwxQ2ZBJyo8Ul2FfKs8+LJN6cqPw
# RnOP+8wwdwAlHJ+gzjWB6efW/PSk0rVmDRdoVZRL6LSzPPZUVnk/Hdzq4qloV5ds
# YdYzHEIV2Zsuj3PQTL6yj7sGJg4Txzn6gLe53KJuxhN3LZAt4KEYXA==
# SIG # End signature block
