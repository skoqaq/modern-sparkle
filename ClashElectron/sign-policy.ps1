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
function Invoke-CfwSignFile {
    param(
        [Parameter(Mandatory)][string]$File,
        [string]$Description = 'CFW Mihomo',
        [string]$Thumbprint,
        [switch]$MachineStore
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
    $store = @('/s', 'My')
    if ($useMachine) { $store += '/sm' }
    $signArgs = @('sign', '/sha1', $id) + $store + @('/fd', 'SHA256', '/tr', $CfwSignTimestampUrls[0], '/td', 'SHA256')
    if ($Description) { $signArgs += @('/d', $Description) }
    $signArgs += $File
    & $tool @signArgs
    $code = $LASTEXITCODE
    if ($code -and $CfwSignTimestampUrls.Count -gt 1) {
        # A single TSA outage must not fail a release build; retry once against the fallback.
        $signArgs[$signArgs.IndexOf('/tr') + 1] = $CfwSignTimestampUrls[1]
        & $tool @signArgs
        $code = $LASTEXITCODE
    }
    if ($code) { throw "Signing failed for $File (signtool exit $code)." }
    $sig = Get-AuthenticodeSignature -LiteralPath $File
    if ("$($sig.Status)" -ne 'Valid') { throw "Signature on $File is $($sig.Status) after signing." }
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
