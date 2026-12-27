#Requires -Version 7.0
<#
Builds the patched CFW 0.20.21 Electron app for Classic and MIUIX on Windows.

Single-OS pipeline (PowerShell 7 + Node + Python + Inno Setup); it no longer needs
WSL, 7z, or the original Clash.for.Windows.Setup.0.20.21.exe. The upstream 0.20.21
build inputs (prettier inputs + runtime static assets extracted once from that
installer) are fetched from the pinned release asset and SHA-256 checked.

Signing uses the shared ClashElectron/sign-policy.ps1: local SimplySign/signtool
certificate by default, or headless Certum SimplySign cloud signing (ssign via
win-sign-helper) when CFW_SIGN_BACKEND=ssign / CERTUM_EMAIL+CERTUM_OTP are set.
#>
[CmdletBinding()]
param(
    [switch]$SkipSign,
    [switch]$NoInno,
    [string]$BaseArchive = '',
    [string]$ReleaseVersion = '2026.12',
    [ValidateSet('', 'Classic', 'MIUIX')][string]$Edition = '',
    [ValidateSet('x64', 'arm64')][string]$Arch = 'x64'
)
$ErrorActionPreference = 'Stop'
[Console]::InputEncoding = [System.Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
$OutputEncoding = [System.Text.UTF8Encoding]::new($false)

$root = Split-Path -Parent $PSScriptRoot
Set-Location $root
$workDir = '.build/work'
$toolsDir = "$workDir/tools"
$originalDir = "$workDir/original"
$appDir = "$workDir/app"
$baseDir = '.build/base-stage'
$stage = '.build/runtime-stage'
$env:CFW_RUNTIME_STAGE = (Join-Path $root $stage)

function Invoke-Checked([string]$Tool, [string[]]$Arguments, [string]$What) {
    & $Tool @Arguments
    if ($LASTEXITCODE) { throw "$What failed ($LASTEXITCODE)" }
}

function Invoke-PrettierStdin([string]$PrettierJs, [string]$Name, [string]$InFile, [string]$OutFile) {
    $node = (Get-Command node -ErrorAction Stop).Source
    $psi = [Diagnostics.ProcessStartInfo]::new($node, @($PrettierJs, '--parser', 'babel', '--stdin-filepath', "$Name.js"))
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $proc = [Diagnostics.Process]::Start($psi)
    $bytes = [IO.File]::ReadAllBytes($InFile)
    $proc.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
    $proc.StandardInput.BaseStream.Close()
    $out = [IO.MemoryStream]::new()
    $proc.StandardOutput.BaseStream.CopyTo($out)
    $proc.WaitForExit()
    if ($proc.ExitCode) { throw "prettier failed for $Name.js ($($proc.ExitCode))" }
    [IO.File]::WriteAllBytes($OutFile, $out.ToArray())
}

function Get-FileSha256([string]$Path) {
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Expand-BaseArchive([string]$Zip) {
    $tmp = '.build/base-extract'
    if (Test-Path -LiteralPath $tmp) { Remove-Item -Recurse -Force -LiteralPath $tmp }
    Expand-Archive -LiteralPath $Zip -DestinationPath $tmp -Force
    if (-not (Test-Path -LiteralPath "$tmp/base-stage/resources/static")) { throw 'Base archive is missing base-stage/resources/static' }
    if (-not (Test-Path -LiteralPath "$tmp/original/dist/electron/index.html")) { throw 'Base archive is missing original/dist/electron' }
    New-Item -ItemType Directory -Force -Path $workDir | Out-Null
    foreach ($pair in @(@("$tmp/base-stage", $baseDir), @("$tmp/original", $originalDir))) {
        if (Test-Path -LiteralPath $pair[1]) {
            for ($try = 0; $try -lt 5; $try++) {
                try { Remove-Item -Recurse -Force -LiteralPath $pair[1] -ErrorAction Stop; break }
                catch { if ($try -eq 4) { throw }; Start-Sleep -Seconds 2 }
            }
        }
        Move-Item -LiteralPath $pair[0] -Destination $pair[1]
    }
    Remove-Item -Recurse -Force -LiteralPath $tmp -ErrorAction SilentlyContinue
}

# --- 1. Upstream 0.20.21 base inputs (pinned release asset, SHA-256 checked) ---
$baseUrl = 'https://github.com/skoqaq/modern-sparkle/releases/download/base-0.20.21/cfw-0.20.21-base.zip'
$baseSha = '0bf73611f960f354a223715e8b24f5b1002af4c7b8a8d5dd55165fdbd330073e'
$baseZip = "$workDir/cfw-0.20.21-base.zip"
$needOriginal = -not (Test-Path -LiteralPath "$originalDir/dist/electron/index.html")
$needBase = -not ((Test-Path -LiteralPath "$baseDir/resources/static") -and (Test-Path -LiteralPath "$baseDir/resources/elevate.exe"))
if ($needOriginal -or $needBase) {
    if (-not $BaseArchive) { $BaseArchive = $baseZip }
    if (-not (Test-Path -LiteralPath $BaseArchive)) {
        Write-Host '[prepare] Downloading 0.20.21 base inputs...'
        New-Item -ItemType Directory -Force -Path $workDir | Out-Null
        $gh = Get-Command gh -ErrorAction SilentlyContinue
        if ($gh) {
            # The repository is private: gh uses GH_TOKEN/GITHUB_TOKEN or the local gh login.
            & $gh.Source release download 'base-0.20.21' --repo 'skoqaq/modern-sparkle' --pattern 'cfw-0.20.21-base.zip' --dir $workDir --clobber
            if ($LASTEXITCODE) { throw "gh release download failed ($LASTEXITCODE)" }
        } else {
            Invoke-Checked 'curl.exe' @('-fLsS', '--retry', '3', $baseUrl, '-o', $BaseArchive) 'base input download'
        }
    }
    if (-not (Test-Path -LiteralPath $BaseArchive)) { throw "Base archive not found: $BaseArchive" }
    $actual = Get-FileSha256 $BaseArchive
    if ($actual -ne $baseSha) { throw "Base input SHA-256 mismatch: $actual" }
    Expand-BaseArchive $BaseArchive
}

# --- 2. Workspace reset and tooling ---
foreach ($dir in $appDir, $stage) {
    if (Test-Path -LiteralPath $dir) {
        for ($try = 0; $try -lt 5; $try++) {
            try { Remove-Item -Recurse -Force -LiteralPath $dir -ErrorAction Stop; break }
            catch { if ($try -eq 4) { throw }; Start-Sleep -Seconds 2 }
        }
    }
}
New-Item -ItemType Directory -Force -Path $toolsDir, $appDir, '.build/packages', "$stage/resources/maintenance", 'dist' | Out-Null

Invoke-Checked 'npm' @('install', '--prefix', $toolsDir, '@electron/asar@4.3.4', 'prettier@3.10.3', 'rcedit@5.0.2', 'rolldown@1.6.0', 'wawoff2@2.0.1', '--no-audit', '--no-fund') 'npm install tools'

# --- 3. Patched app sources ---
Copy-Item -Recurse -Force "$originalDir/dist" "$appDir/"
Copy-Item -Force "$PSScriptRoot/package.json", "$PSScriptRoot/package-lock.json" "$appDir/"
Push-Location $appDir
try {
    Invoke-Checked 'npm' @('ci', '--omit=dev', '--ignore-scripts', '--no-audit', '--no-fund') 'npm ci app'
} finally { Pop-Location }

$prettierJs = (Resolve-Path -LiteralPath "$toolsDir/node_modules/prettier/bin/prettier.cjs").Path
# patch.py consumes .build/work/cfw-render.js (renamed from renderer) and cfw-main.js.
foreach ($pair in @(@('renderer', 'render'), @('main', 'main'))) {
    Invoke-PrettierStdin $prettierJs $pair[0] "$originalDir/dist/electron/$($pair[0]).js" "$workDir/cfw-$($pair[1]).js"
}

# --- 4. Runtime downloads (parallel, hash-checked) ---
$electronZip = if ($Arch -eq 'arm64') { "$workDir/cfw-electron-arm64.zip" } else { "$workDir/cfw-electron.zip" }
$mihomoZip = if ($Arch -eq 'arm64') { "$workDir/cfw-mihomo-arm64.zip" } else { "$workDir/cfw-mihomo.zip" }
$electronUrl = if ($Arch -eq 'arm64') {
    'https://github.com/electron/electron/releases/download/v45.8.2/electron-v45.8.2-win32-arm64.zip'
} else {
    'https://github.com/electron/electron/releases/download/v45.8.2/electron-v45.8.2-win32-x64.zip'
}
$electronSha = if ($Arch -eq 'arm64') {
    '5d12016a128e277d8f765daccd6102ceae349f526b6f77879fb7b75fe8a55e94'
} else {
    '995589212d0daceb6e37e828dcc565765c343aba9bf2b7acbc4f912c8b1be3b3'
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
$artifacts = @(
    @{ Url = $electronUrl; Out = $electronZip; Sha = $electronSha },
    @{ Url = 'https://github.com/OpenVPN/tap-windows6/releases/download/9.27.0/dist.win10.zip'; Out = "$workDir/tap-windows.zip"; Sha = '36e2609b7ceefedcb978ce5c48caf9e0e5af83423717c4e2e3c1d7ebca8f62a5' },
    @{ Url = $mihomoUrl; Out = $mihomoZip; Sha = $mihomoSha },
    @{ Url = 'https://raw.githubusercontent.com/MetaCubeX/mihomo/v1.19.36/LICENSE'; Out = "$stage/resources/maintenance/mihomo-LICENSE"; Sha = '' },
    @{ Url = 'https://hyperos.mi.com/font-download/MiSans%E5%AD%97%E4%BD%93%E7%9F%A5%E8%AF%86%E4%BA%A7%E6%9D%83%E8%AE%B8%E5%8F%AF%E5%8D%8F%E8%AE%AE.pdf'; Out = "$stage/resources/maintenance/MiSans-License.pdf"; Sha = '' }
)
if ($Arch -eq 'arm64') {
    $artifacts += @{ Url = 'https://www.wintun.net/builds/wintun-0.14.1.zip'; Out = "$workDir/wintun-0.14.1.zip"; Sha = '' }
}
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

# --- 5. Runtime stage assembly ---
Expand-Archive -LiteralPath $electronZip -DestinationPath $stage -Force
$electronDrop = 'LICENSES.chromium.html', 'electron_wer.dll', 'dxcompiler.dll', 'vk_swiftshader.dll', 'vk_swiftshader_icd.json', 'vulkan-1.dll', 'resources/default_app.asar'
foreach ($rel in $electronDrop) {
    $path = Join-Path $stage $rel
    if (Test-Path -LiteralPath $path) { Remove-Item -Force -LiteralPath $path }
}
Get-ChildItem -LiteralPath "$stage/locales" -File | Where-Object { $_.Name -notin 'en-US.pak', 'zh-CN.pak' } | Remove-Item -Force
Copy-Item -Force "$stage/electron.exe" '.build/electron-unsigned.exe'
Move-Item -Force "$stage/electron.exe" "$stage/Clash for Windows.exe"
Copy-Item -Recurse -Force "$baseDir/resources/static" "$stage/resources/"
Copy-Item -Force "$baseDir/resources/elevate.exe" "$stage/resources/elevate.exe"

$tapTemp = "$workDir/tap-unpacked"
$mihomoTemp = "$workDir/mihomo-unpacked"
foreach ($dir in $tapTemp, $mihomoTemp) { if (Test-Path -LiteralPath $dir) { Remove-Item -Recurse -Force -LiteralPath $dir } }
Expand-Archive -LiteralPath "$workDir/tap-windows.zip" -DestinationPath $tapTemp -Force
$tapDst = "$stage/resources/static/files/win/common/tun2socks/amd64"
New-Item -ItemType Directory -Force -Path $tapDst | Out-Null
$tapArchDir = if ($Arch -eq 'arm64') { 'arm64' } else { 'amd64' }
foreach ($name in 'OemVista.inf', 'tap0901.cat', 'tap0901.sys') {
    $src = Get-ChildItem -LiteralPath $tapTemp -Recurse -File -Filter $name | Where-Object { $_.Directory.Name -eq $tapArchDir } | Select-Object -First 1
    if (-not $src) { $src = Get-ChildItem -LiteralPath $tapTemp -Recurse -File -Filter $name | Select-Object -First 1 }
    if (-not $src) { throw "tap-windows archive is missing $name ($tapArchDir)" }
    Copy-Item -Force $src.FullName (Join-Path $tapDst $name)
}
if ($Arch -eq 'arm64') {
    $wintunTemp = "$workDir/wintun-unpacked"
    if (Test-Path -LiteralPath $wintunTemp) { Remove-Item -Recurse -Force -LiteralPath $wintunTemp }
    Expand-Archive -LiteralPath "$workDir/wintun-0.14.1.zip" -DestinationPath $wintunTemp -Force
    $wintunDll = Join-Path $wintunTemp 'wintun/bin/arm64/wintun.dll'
    if (-not (Test-Path -LiteralPath $wintunDll)) { throw 'wintun-0.14.1.zip is missing wintun/bin/arm64/wintun.dll' }
    Copy-Item -Force -LiteralPath $wintunDll -Destination "$stage/resources/static/files/win/x64/wintun.dll"
    Remove-Item -Recurse -Force -LiteralPath $wintunTemp -ErrorAction SilentlyContinue
}
Expand-Archive -LiteralPath $mihomoZip -DestinationPath $mihomoTemp -Force
$mihomoExe = Get-ChildItem -LiteralPath $mihomoTemp -Recurse -File -Filter '*.exe' | Select-Object -First 1
if (-not $mihomoExe) { throw 'mihomo archive has no .exe' }
Copy-Item -Force $mihomoExe.FullName "$stage/resources/static/files/win/x64/mihomo.exe"
foreach ($dir in $tapTemp, $mihomoTemp) { Remove-Item -Recurse -Force -LiteralPath $dir -ErrorAction SilentlyContinue }

$stageDrop = @(
    "$stage/LICENSES.chromium.html", "$stage/electron_wer.dll", "$stage/dxcompiler.dll", "$stage/vk_swiftshader.dll",
    "$stage/vk_swiftshader_icd.json", "$stage/vulkan-1.dll", "$stage/resources/default_app.asar", "$stage/resources/subconverter",
    "$stage/resources/static/files/win/x64/clash-win64.exe", "$stage/resources/static/files/win/x64/clash-win64.exe.sign",
    "$stage/resources/static/files/win/x64/service/service.exe", "$stage/resources/static/files/win/x64/service/clash-core-service.exe",
    "$stage/resources/static/files/win/common/service.yml",
    "$stage/resources/static/files/win/common/tun2socks/tap-windows-installer.exe", "$stage/resources/static/files/win/common/tun2socks/i386"
)
for ($try = 0; $try -lt 5; $try++) {
    try {
        foreach ($path in $stageDrop) {
            if (Test-Path -LiteralPath $path) { Remove-Item -Recurse -Force -LiteralPath $path -ErrorAction Stop }
        }
        break
    } catch {
        if ($try -eq 4) { throw }
        Start-Sleep -Seconds 2
    }
}

function Build-MihomoService([string]$Destination) {
    $cargoExe = (Get-Command cargo -ErrorAction SilentlyContinue)?.Source
    $savedRustup = $env:RUSTUP_HOME
    $savedCargo = $env:CARGO_HOME
    $savedTarget = $env:CARGO_TARGET_DIR
    try {
        if (-not $cargoExe) {
            foreach ($cand in @(
                @{ Bin = 'ClashModern/.build/cargo/bin/cargo.exe'; Rustup = 'ClashModern/.build/rustup'; Cargo = 'ClashModern/.build/cargo' },
                @{ Bin = 'ClashNative/.build/windows-sdk/cargo/bin/cargo.exe'; Rustup = 'ClashNative/.build/windows-sdk/rustup'; Cargo = 'ClashNative/.build/windows-sdk/cargo' }
            )) {
                $full = Join-Path $root $cand.Bin
                if (Test-Path -LiteralPath $full) {
                    $cargoExe = $full
                    $env:RUSTUP_HOME = Join-Path $root $cand.Rustup
                    $env:CARGO_HOME = Join-Path $root $cand.Cargo
                    break
                }
            }
        }
        if (-not $cargoExe) { throw 'Rust cargo toolchain not found (install Rust or provision ClashModern/.build/cargo).' }
        $vcvars = Join-Path $root 'ClashNative/.build/msvc/VC/Auxiliary/Build/vcvars64.bat'
        if (-not (Get-Command link.exe -ErrorAction SilentlyContinue) -and (Test-Path -LiteralPath $vcvars)) {
            $vcDir = Split-Path -Parent $vcvars
            $envDump = cmd.exe /c "cd /d `"$vcDir`" && call vcvars64.bat >nul 2>&1 && set"
            foreach ($line in $envDump) {
                $eq = $line.IndexOf('=')
                if ($eq -gt 0) {
                    $k = $line.Substring(0, $eq)
                    $v = $line.Substring($eq + 1)
                    if ($k -in 'PATH','INCLUDE','LIB','LIBPATH','WindowsSdkDir','WindowsSDKVersion','UCRTVersion','VCToolsInstallDir','VCToolsVersion') {
                        Set-Item -Path "Env:$k" -Value $v
                    }
                }
            }
        }
        $targetDir = Join-Path $root '.build/electron-service-target'
        $env:CARGO_TARGET_DIR = $targetDir
        $buildArgs = @('build', '--release', '--locked')
        $built = Join-Path $targetDir 'release/MihomoService.exe'
        if ($Arch -eq 'arm64' -and $env:PROCESSOR_ARCHITECTURE -ne 'ARM64') {
            $hasArm64Msvc = @(Get-ChildItem -Path (Join-Path $root 'ClashNative/.build/msvc/VC/Tools/MSVC/*/lib/arm64') -ErrorAction SilentlyContinue).Count -gt 0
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

foreach ($name in 'maintenance.ps1', 'sign.ps1', 'sign-policy.ps1', 'brand-core.ps1', 'app.ico') {
    Copy-Item -Force (Join-Path $PSScriptRoot $name) "$stage/resources/maintenance/$name"
}
$staleWinSwLicense = "$stage/resources/maintenance/WinSW-LICENSE.txt"
if (Test-Path -LiteralPath $staleWinSwLicense) { Remove-Item -Force -LiteralPath $staleWinSwLicense }
Build-MihomoService "$stage/resources/maintenance/MihomoService.exe"
Copy-Item -Force "$toolsDir/node_modules/rcedit/bin/rcedit-x64.exe" "$stage/resources/maintenance/"
Copy-Item -Force "$toolsDir/node_modules/rcedit/LICENSE" "$stage/resources/maintenance/rcedit-LICENSE.txt"

# --- 6. Branding, signing, packaging ---
$rcedit = (Resolve-Path -LiteralPath "$toolsDir/node_modules/rcedit/bin/rcedit-x64.exe").Path
& (Join-Path $PSScriptRoot 'brand-core.ps1') -Editor $rcedit -Core (Resolve-Path -LiteralPath "$stage/resources/static/files/win/x64/mihomo.exe").Path -Icon (Resolve-Path -LiteralPath "$PSScriptRoot/app.ico").Path -Version '1.19.36'
if (-not $SkipSign) {
    & (Join-Path $PSScriptRoot 'sign-runtime.ps1') -StagePath $stage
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
