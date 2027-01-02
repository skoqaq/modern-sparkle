#Requires -Version 7.0
<#
Builds the native Vue 3 + TypeScript ClashElectron app (Classic and MIUIX) on Windows.

Single-OS pipeline (PowerShell 7 + Node + Python + Inno Setup) — no longer downloads
or patches upstream CFW 0.20.21 (cfw-0.20.21-base.zip / patch.py / prettier / Vue 2).

Signing uses the shared ClashElectron/sign-policy.ps1: local SimplySign/signtool
certificate by default, or headless Certum SimplySign cloud signing (ssign via
win-sign-helper) when CFW_SIGN_BACKEND=ssign / CERTUM_EMAIL+CERTUM_OTP are set.
#>
[CmdletBinding()]
param(
    [switch]$SkipSign,
    [switch]$NoInno,
    [switch]$UseSystemCargo,
    [string]$ReleaseVersion = '',
    [ValidateSet('', 'Classic', 'MIUIX')][string]$Edition = '',
    [ValidateSet('x64', 'arm64')][string]$Arch = 'x64'
)
$ErrorActionPreference = 'Stop'
$useSystemCargo = [bool]$UseSystemCargo
[Console]::InputEncoding = [System.Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
$OutputEncoding = [System.Text.UTF8Encoding]::new($false)

. (Join-Path $PSScriptRoot 'version.ps1')
$ReleaseVersion = Get-CfwReleaseVersion $ReleaseVersion

$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
$workDir = '.build/work'
$toolsDir = "$workDir/tools"
$appSrcDir = Join-Path $PSScriptRoot 'app'
$stage = '.build/runtime-stage'
$env:CFW_RUNTIME_STAGE = (Join-Path $root $stage)

function Invoke-Checked([string]$Tool, [string[]]$Arguments, [string]$What) {
    & $Tool @Arguments
    if ($LASTEXITCODE) { throw "$What failed ($LASTEXITCODE)" }
}

function Get-FileSha256([string]$Path) {
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Test-CfwMmdbMarker([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }
    $mmdbBytes = [IO.File]::ReadAllBytes($Path)
    if ($mmdbBytes.Length -le 102400) { return $false }
    $mmdbMarker = [byte[]](0xAB, 0xCD, 0xEF) + [Text.Encoding]::ASCII.GetBytes('MaxMind.com')
    $searchStart = [Math]::Max(0, $mmdbBytes.Length - 131072)
    for ($i = $mmdbBytes.Length - $mmdbMarker.Length; $i -ge $searchStart; $i--) {
        if ($mmdbBytes[$i] -ne 0xAB) { continue }
        $ok = $true
        for ($j = 1; $j -lt $mmdbMarker.Length; $j++) {
            if ($mmdbBytes[$i + $j] -ne $mmdbMarker[$j]) { $ok = $false; break }
        }
        if ($ok) { return $true }
    }
    return $false
}

function Get-CfwMaxMindCountryMmdb([string]$Destination) {
    $account = $env:CFW_MAXMIND_ACCOUNT_ID
    $key = $env:CFW_MAXMIND_LICENSE_KEY
    if (-not $account -or -not $key) { return $false }
    $tmp = Join-Path $workDir 'mmdb-maxmind'
    if (Test-Path -LiteralPath $tmp) { Remove-Item -Recurse -Force -LiteralPath $tmp }
    New-Item -ItemType Directory -Force -Path $tmp | Out-Null
    try {
        $tar = Join-Path $tmp 'GeoLite2-Country.tar.gz'
        $pair = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("${account}:${key}"))
        $headers = @{ Authorization = "Basic $pair" }
        Invoke-WebRequest -Uri 'https://download.maxmind.com/geoip/databases/GeoLite2-Country/download?suffix=tar.gz' -Headers $headers -OutFile $tar -UseBasicParsing
        $tarExe = Join-Path ([Environment]::GetFolderPath('Windows')) 'System32\tar.exe'
        $extract = Join-Path $tmp 'extract'
        New-Item -ItemType Directory -Force -Path $extract | Out-Null
        & $tarExe -xzf $tar -C $extract
        if ($LASTEXITCODE) { throw "tar failed ($LASTEXITCODE)" }
        $found = Get-ChildItem -LiteralPath $extract -Recurse -File -Filter 'GeoLite2-Country.mmdb' | Select-Object -First 1
        if (-not $found) { throw 'GeoLite2-Country.mmdb missing from MaxMind archive' }
        if (-not (Test-CfwMmdbMarker $found.FullName)) { throw 'MaxMind Country.mmdb marker invalid' }
        Copy-Item -Force -LiteralPath $found.FullName -Destination $Destination
        (Get-Item -LiteralPath $Destination).LastWriteTime = Get-Date
        return $true
    } catch {
        Write-Warning "MaxMind MMDB fallback failed: $($_.Exception.Message)"
        return $false
    } finally {
        Remove-Item -Recurse -Force -LiteralPath $tmp -ErrorAction SilentlyContinue
    }
}

# --- 1. Workspace reset and minimal packaging tools ---
if (Test-Path -LiteralPath $stage) {
    for ($try = 0; $try -lt 5; $try++) {
        try { Remove-Item -Recurse -Force -LiteralPath $stage -ErrorAction Stop; break }
        catch { if ($try -eq 4) { throw }; Start-Sleep -Seconds 2 }
    }
}
New-Item -ItemType Directory -Force -Path $toolsDir, '.build/packages', "$stage/resources/maintenance", "$stage/resources/static/files/default", "$stage/resources/static/files/win/x64", "$stage/resources/static/files/win/common", 'dist' | Out-Null

$toolsManifestDir = Join-Path $PSScriptRoot 'tools'
Copy-Item -Force -LiteralPath (Join-Path $toolsManifestDir 'package.json'), (Join-Path $toolsManifestDir 'package-lock.json') -Destination $toolsDir
Invoke-Checked 'npm' @('ci', '--prefix', $toolsDir, '--no-audit', '--no-fund') 'npm ci tools'
$rceditPath = Join-Path $toolsDir 'node_modules/rcedit/bin/rcedit-x64.exe'
if (-not (Test-Path -LiteralPath $rceditPath)) { throw "rcedit binary missing after npm ci: $rceditPath" }
$rceditSha = '3e7801db1a5edbec91b49a24a094aad776cb4515488ea5a4ca2289c400eade2a'
if ((Get-FileSha256 $rceditPath) -ne $rceditSha) { throw 'rcedit-x64.exe SHA-256 mismatch.' }

# --- 2. Build native Vue 3 + TypeScript app (ClashElectron/app) ---
Push-Location $appSrcDir
try {
    Invoke-Checked 'npm' @('ci', '--no-audit', '--no-fund') 'npm ci ClashElectron/app'
    Invoke-Checked 'npm' @('run', 'typecheck') 'typecheck ClashElectron/app'
    Invoke-Checked 'npm' @('run', 'test') 'test ClashElectron/app'
    Invoke-Checked 'npm' @('run', 'build') 'build ClashElectron/app'
} finally { Pop-Location }

# --- 3. Runtime downloads (parallel, hash-checked) ---
$electronZip = if ($Arch -eq 'arm64') { "$workDir/cfw-electron-arm64.zip" } else { "$workDir/cfw-electron.zip" }
$mihomoZip = if ($Arch -eq 'arm64') { "$workDir/cfw-mihomo-arm64.zip" } else { "$workDir/cfw-mihomo.zip" }
$electronUrl = if ($Arch -eq 'arm64') {
    'https://github.com/electron/electron/releases/download/v45.8.3/electron-v45.8.3-win32-arm64.zip'
} else {
    'https://github.com/electron/electron/releases/download/v45.8.3/electron-v45.8.3-win32-x64.zip'
}
$electronSha = if ($Arch -eq 'arm64') {
    'e247a247a9fb8751a72dedffa3fee00017a5b734f0a33afd83c76916e087753f'
} else {
    'ecd177071a451c969516cc945187ea1c9dcd5c95804c852081e8d36a994c7600'
}
$mihomoUrl = if ($Arch -eq 'arm64') {
    'https://github.com/MetaCubeX/mihomo/releases/download/v1.19.36/mihomo-windows-arm64-v1.19.36.zip'
} else {
    'https://github.com/MetaCubeX/mihomo/releases/download/v1.19.36/mihomo-windows-amd64-v1-v1.19.36.zip'
}
$mihomoSha = if ($Arch -eq 'arm64') {
    '814bfafc43d5d5ddc51b7cf9d8c97f8a083a84b8ba9aab1a002d6ca4a69a96ed'
} else {
    'a8d1ed596cf647bcc6075a4b277c75b5a11335e4c8d894efc3d663c412f99da1'
}
$countryMmdb = "$workDir/Country.mmdb"
$wintunSha = '07c256185d6ee3652e09fa55c0b673e2624b565e02c4b9091c79ca7d2f24ef51'
$artifacts = @(
    @{ Url = $electronUrl; Out = $electronZip; Sha = $electronSha },
    @{ Url = $mihomoUrl; Out = $mihomoZip; Sha = $mihomoSha },
    @{ Url = 'https://www.wintun.net/builds/wintun-0.14.1.zip'; Out = "$workDir/wintun-0.14.1.zip"; Sha = $wintunSha },
    @{ Url = 'https://raw.githubusercontent.com/MetaCubeX/mihomo/v1.19.36/LICENSE'; Out = "$stage/resources/maintenance/mihomo-LICENSE"; Sha = '3972dc9744f6499f0f9b2dbf76696f2ae7ad8af9b23dde66d6af86c9dfb36986' },
    @{ Url = 'https://hyperos.mi.com/font-download/MiSans%E5%AD%97%E4%BD%93%E7%9F%A5%E8%AF%86%E4%BA%A7%E6%9D%83%E8%AE%B8%E5%8F%AF%E5%8D%8F%E8%AE%AE.pdf'; Out = "$stage/resources/maintenance/MiSans-License.pdf"; Sha = '4a93a27cd2bd81b3b5ecfd0a853144a876fa26938a93a68443c67d74172fcb86' }
)
$running = @()
foreach ($item in $artifacts) {
    if (Test-Path -LiteralPath $item.Out) {
        if ($item.Sha) { if ((Get-FileSha256 $item.Out) -eq $item.Sha) { continue } }
        else { continue }
        Remove-Item -Force -LiteralPath $item.Out
    }
    $running += Start-Process -FilePath 'curl.exe' -ArgumentList @('-fLsS', '--retry', '3', $item.Url, '-o', $item.Out) -PassThru -WindowStyle Hidden
}
foreach ($proc in $running) { $proc.WaitForExit() }
foreach ($item in $artifacts) {
    if (-not (Test-Path -LiteralPath $item.Out)) { throw "Missing download: $($item.Out)" }
    if ($item.Sha) {
        $actual = Get-FileSha256 $item.Out
        if ($actual -ne $item.Sha) { throw "SHA-256 mismatch for $($item.Out): $actual" }
    }
}

# Country.mmdb: prefer the aggregated MetaCubeX database checked into the
# repository (better China IP coverage), then the MetaCubeX mirror, then the
# official MaxMind endpoint (Basic Auth via CFW_MAXMIND_ACCOUNT_ID /
# CFW_MAXMIND_LICENSE_KEY) as a last resort. Credentials never enter the repo.
$mmdbFresh = (Test-Path -LiteralPath $countryMmdb) -and
    (((Get-Date).ToUniversalTime() - (Get-Item -LiteralPath $countryMmdb).LastWriteTimeUtc).TotalHours -lt 24) -and
    (Test-CfwMmdbMarker $countryMmdb)
$bundledMmdb = Join-Path $PSScriptRoot 'assets/Country.mmdb'
if (-not $mmdbFresh -and (Test-CfwMmdbMarker $bundledMmdb)) {
    Copy-Item -Force -LiteralPath $bundledMmdb -Destination $countryMmdb
    (Get-Item -LiteralPath $countryMmdb).LastWriteTime = Get-Date
    $mmdbFresh = $true
}
if (-not $mmdbFresh) {
    Remove-Item -Force -LiteralPath $countryMmdb -ErrorAction SilentlyContinue
    Write-Warning 'Bundled Country.mmdb is missing or invalid; trying authenticated MaxMind backup.'
    if (-not (Get-CfwMaxMindCountryMmdb $countryMmdb)) {
        throw 'Unable to obtain a valid Country.mmdb (restore ClashElectron/assets/Country.mmdb or configure CFW_MAXMIND_ACCOUNT_ID / CFW_MAXMIND_LICENSE_KEY).'
    }
}

# --- 4. Runtime stage assembly ---
Expand-Archive -LiteralPath $electronZip -DestinationPath $stage -Force
$electronDrop = 'electron_wer.dll', 'dxcompiler.dll', 'vk_swiftshader.dll', 'vk_swiftshader_icd.json', 'vulkan-1.dll', 'resources/default_app.asar'
if (-not (Test-Path -LiteralPath "$stage/LICENSES.chromium.html")) {
    throw 'Electron archive is missing LICENSES.chromium.html required for third-party notices.'
}
foreach ($rel in $electronDrop) {
    $path = Join-Path $stage $rel
    if (Test-Path -LiteralPath $path) { Remove-Item -Force -LiteralPath $path }
}
Get-ChildItem -LiteralPath "$stage/locales" -File | Where-Object { $_.Name -notin 'en-US.pak', 'zh-CN.pak' } | Remove-Item -Force
Copy-Item -Force "$stage/electron.exe" '.build/electron-unsigned.exe'
Move-Item -Force "$stage/electron.exe" "$stage/Clash for Windows.exe"

# Wintun driver DLL
$wintunTemp = "$workDir/wintun-unpacked"
if (Test-Path -LiteralPath $wintunTemp) { Remove-Item -Recurse -Force -LiteralPath $wintunTemp }
Expand-Archive -LiteralPath "$workDir/wintun-0.14.1.zip" -DestinationPath $wintunTemp -Force
$wintunArchDir = if ($Arch -eq 'arm64') { 'arm64' } else { 'amd64' }
$wintunDll = Join-Path $wintunTemp "wintun/bin/$wintunArchDir/wintun.dll"
if (-not (Test-Path -LiteralPath $wintunDll)) { throw "wintun-0.14.1.zip is missing wintun/bin/$wintunArchDir/wintun.dll" }
Copy-Item -Force -LiteralPath $wintunDll -Destination "$stage/resources/static/files/win/x64/wintun.dll"
Remove-Item -Recurse -Force -LiteralPath $wintunTemp -ErrorAction SilentlyContinue

# Validate and copy fresh Country.mmdb
if (-not (Test-CfwMmdbMarker $countryMmdb)) { throw 'Downloaded Country.mmdb is invalid or too small.' }
Copy-Item -Force -LiteralPath $countryMmdb -Destination "$stage/resources/static/files/default/Country.mmdb"

# TAP driver / UWP loopback helpers from the extracted 0.20.21 base runtime, when present locally.
# Only amd64 TAP assets are policy-approved; i386 copies would fail the third-party hash gate.
foreach ($baseStage in @('.build/base-stage', '.build/base', '.build/cfw-0.20.21-reference/app')) {
    $baseCommon = Join-Path $baseStage 'resources/static/files/win/common'
    if (Test-Path -LiteralPath $baseCommon) {
        $destCommon = Join-Path $stage 'resources/static/files/win/common'
        foreach ($rel in 'EnableLoopback.exe', 'tun2socks/amd64/tapinstall.exe', 'tun2socks/amd64/tap0901.sys', 'tun2socks/amd64/tap0901.cat', 'tun2socks/amd64/OemVista.inf', 'tun2socks/add_tap_device.bat', 'tun2socks/find_tap_device_name.bat', 'tun2socks/remove_tap_device.bat') {
            $src = Join-Path $baseCommon $rel
            if (Test-Path -LiteralPath $src -PathType Leaf) {
                $dst = Join-Path $destCommon $rel
                New-Item -ItemType Directory -Force -Path (Split-Path -Parent $dst) | Out-Null
                Copy-Item -Force -LiteralPath $src -Destination $dst
            }
        }
        $tun = Join-Path $baseStage 'resources/static/files/win/x64/go-tun2socks.exe'
        if (Test-Path -LiteralPath $tun -PathType Leaf) {
            Copy-Item -Force -LiteralPath $tun -Destination (Join-Path $stage 'resources/static/files/win/x64/go-tun2socks.exe')
        }
    }
}

# Mihomo core
$mihomoTemp = "$workDir/mihomo-unpacked"
if (Test-Path -LiteralPath $mihomoTemp) { Remove-Item -Recurse -Force -LiteralPath $mihomoTemp }
Expand-Archive -LiteralPath $mihomoZip -DestinationPath $mihomoTemp -Force
$mihomoExe = Get-ChildItem -LiteralPath $mihomoTemp -Recurse -File -Filter '*.exe' | Select-Object -First 1
if (-not $mihomoExe) { throw 'mihomo archive has no .exe' }
# Branding provenance gate: the extracted core must match the manifest's pinned upstream
# hash for this architecture before it may be branded or signed.
. (Join-Path $PSScriptRoot 'sign-policy.ps1')
$policyEntry = @((Get-CfwBinaryPolicy).projectDerived | Where-Object { $_.name -ieq 'mihomo.exe' }) | Select-Object -First 1
$policyArch = if ($Arch -eq 'arm64') { 'arm64' } else { 'amd64' }
$mihomoUpstream = @($policyEntry.upstreamHashes | Where-Object { $_.arch -eq $policyArch }) | Select-Object -First 1
if (-not $mihomoUpstream) { throw "binary-policy.json has no pinned upstream mihomo hash for arch '$policyArch'." }
$mihomoUpstreamSha = Get-FileSha256 $mihomoExe.FullName
if ($mihomoUpstreamSha -ne $mihomoUpstream.sha256.ToLowerInvariant()) {
    throw "Extracted mihomo core hash mismatch: $mihomoUpstreamSha (expected $($mihomoUpstream.sha256) from $($mihomoUpstream.source))."
}
Copy-Item -Force $mihomoExe.FullName "$stage/resources/static/files/win/x64/mihomo.exe"
Remove-Item -Recurse -Force -LiteralPath $mihomoTemp -ErrorAction SilentlyContinue

# --- 5. Maintenance scripts and Rust SCM service host ---
function Build-MihomoService([string]$Destination) {
    $savedRustup = $env:RUSTUP_HOME
    $savedCargo = $env:CARGO_HOME
    $savedTarget = $env:CARGO_TARGET_DIR
    try {
        if (-not (Get-Command Get-CfwBuildToolLayout -ErrorAction SilentlyContinue)) {
            . (Join-Path $root '.build-tool/scripts/resolve-build-tool.lib.ps1')
        }
        $btLayout = Get-CfwBuildToolLayout -Root $root
        $modernRustup = if ($btLayout.RustupHome.Path) { $btLayout.RustupHome.Path } else { Join-Path $root 'ClashModern/.build/rustup' }
        $modernCargo = if ($btLayout.CargoHome.Path) { $btLayout.CargoHome.Path } else { Join-Path $root 'ClashModern/.build/cargo' }
        $toolchain = 'stable-x86_64-pc-windows-msvc'
        $settingsPath = Join-Path $modernRustup 'settings.toml'
        if (Test-Path -LiteralPath $settingsPath) {
            $m = Select-String -LiteralPath $settingsPath -Pattern '^\s*default_toolchain\s*=\s*"([^"]+)"' | Select-Object -First 1
            if ($m -and $m.Matches[0].Groups[1].Value -match 'x86_64-pc-windows-msvc$') {
                $toolchain = $m.Matches[0].Groups[1].Value
            }
        }
        $vendoredCargo = Join-Path $modernRustup "toolchains/$toolchain/bin/cargo.exe"
        $cargoExe = if (Test-Path -LiteralPath $vendoredCargo) {
            $env:RUSTUP_HOME = $modernRustup
            $env:CARGO_HOME = $modernCargo
            $vendoredCargo
        } elseif ($useSystemCargo) {
            (Get-Command cargo -ErrorAction Stop).Source
        } else {
            throw "Vendored cargo not found at $vendoredCargo. Run with -UseSystemCargo to use PATH cargo explicitly."
        }
        $targetDir = Join-Path $root '.build/electron-service-target'
        $env:CARGO_TARGET_DIR = $targetDir
        $buildArgs = @('build', '--locked', '--release')
        $built = Join-Path $targetDir 'release/MihomoService.exe'
        if ($Arch -eq 'arm64') {
            $msvcRoot = if ($btLayout.MsvcRoot.Path) { $btLayout.MsvcRoot.Path } else { Join-Path $root 'ClashNative/.build/msvc' }
            $hasArm64Msvc = [bool](Get-ChildItem -LiteralPath (Join-Path $msvcRoot 'VC/Tools/MSVC') -Directory -ErrorAction SilentlyContinue | Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'lib/arm64') })
            $rustupExe = Join-Path (Split-Path -Parent $cargoExe) 'rustup.exe'
            $hasRustTarget = (Test-Path -LiteralPath $rustupExe) -and ((& $rustupExe target list --installed) -contains 'aarch64-pc-windows-msvc')
            if ($hasArm64Msvc -and $hasRustTarget) {
                $buildArgs += @('--target', 'aarch64-pc-windows-msvc')
                $built = Join-Path $targetDir 'aarch64-pc-windows-msvc/release/MihomoService.exe'
            } else {
                Write-Warning 'MSVC ARM64 libs or aarch64-pc-windows-msvc target unavailable on x64 host; building x64 MihomoService.exe (runs under Win11 ARM64 emulation).'
            }
        }
        Push-Location (Join-Path $PSScriptRoot 'service')
        try {
            Invoke-Checked $cargoExe $buildArgs 'cargo build MihomoService'
        } finally { Pop-Location }
        if (-not (Test-Path -LiteralPath $built)) { throw "Built MihomoService.exe missing: $built" }
        Copy-Item -Force -LiteralPath $built -Destination $Destination
    } finally {
        $env:RUSTUP_HOME = $savedRustup
        $env:CARGO_HOME = $savedCargo
        $env:CARGO_TARGET_DIR = $savedTarget
    }
}

foreach ($name in 'maintenance.ps1', 'general-windows.ps1', 'sign.ps1', 'sign-policy.ps1', 'brand-core.ps1', 'app.ico') {
    Copy-Item -Force (Join-Path $PSScriptRoot $name) "$stage/resources/maintenance/$name"
}
$repoRoot = Split-Path -Parent $PSScriptRoot
Copy-Item -Force -LiteralPath (Join-Path $repoRoot 'LICENSE') -Destination "$stage/resources/maintenance/LICENSE"
Copy-Item -Force -LiteralPath (Join-Path $repoRoot 'THIRD_PARTY_NOTICES.md') -Destination "$stage/resources/maintenance/THIRD_PARTY_NOTICES.md"
Copy-Item -Force -LiteralPath (Join-Path $repoRoot 'tools/binary-policy.json') -Destination "$stage/resources/maintenance/binary-policy.json"
$sandboxRunner = Join-Path $PSScriptRoot 'app/dist/main/js-sandbox-runner.cjs'
if (-not (Test-Path -LiteralPath $sandboxRunner)) { throw "Missing sandbox runner: $sandboxRunner" }
Copy-Item -Force -LiteralPath $sandboxRunner -Destination "$stage/resources/js-sandbox-runner.cjs"
Build-MihomoService "$stage/resources/maintenance/MihomoService.exe"
Copy-Item -Force "$toolsDir/node_modules/rcedit/bin/rcedit-x64.exe" "$stage/resources/maintenance/"
Copy-Item -Force "$toolsDir/node_modules/rcedit/LICENSE" "$stage/resources/maintenance/rcedit-LICENSE.txt"

# --- 6. Branding, signing, packaging ---
$rcedit = (Resolve-Path -LiteralPath "$toolsDir/node_modules/rcedit/bin/rcedit-x64.exe").Path
& (Join-Path $PSScriptRoot 'brand-core.ps1') -Editor $rcedit -Core (Resolve-Path -LiteralPath "$stage/resources/static/files/win/x64/mihomo.exe").Path -Icon (Resolve-Path -LiteralPath "$PSScriptRoot/app.ico").Path -Version '1.19.36' -ExpectedUpstreamSha256 $mihomoUpstreamSha -UpstreamSource $mihomoUpstream.source
if (-not $SkipSign) {
    & (Join-Path $PSScriptRoot 'sign-runtime.ps1') -StagePath $stage
} else {
    # Loud bypass: record exactly which files a -SkipSign run leaves unsigned so release
    # gates and auditors can detect unsigned output (verify-binary-policy.ps1 checks this).
    . (Join-Path $PSScriptRoot 'sign-policy.ps1')
    $unsigned = @(Get-ChildItem -LiteralPath $stage -Recurse -File |
        Where-Object { $_.Extension -in '.exe', '.dll', '.ps1' } |
        Where-Object { "$((Get-AuthenticodeSignature -LiteralPath $_.FullName).Status)" -ne 'Valid' } |
        ForEach-Object { $_.FullName })
    Write-CfwSigningBypass -Directory '.build/packages' -Reason 'prepare.ps1 -SkipSign' -Files $unsigned -Warning 'Build completed with -SkipSign: the runtime stage was NOT signed.'
}

$packageArgs = @()
if ($Edition) { $packageArgs += $Edition } else { $packageArgs += 'Classic', 'MIUIX' }
$packageArgs += "--version=$ReleaseVersion"
$packageArgs += "--arch=$Arch"
if ($SkipSign) { $packageArgs += '--skip-sign' }
if ($NoInno) { $packageArgs += '--no-inno' }
$python = if (Get-Command python -ErrorAction SilentlyContinue) { (Get-Command python).Source } else { (Get-Command py).Source }
$pyArgs = @((Join-Path $PSScriptRoot 'package.py')) + $packageArgs
& $python @pyArgs
if ($LASTEXITCODE) { throw "package.py failed ($LASTEXITCODE)" }
