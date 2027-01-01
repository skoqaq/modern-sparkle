#Requires -Version 7.0
[CmdletBinding()]
param()

$ErrorActionPreference = "Stop"
[Console]::InputEncoding = [System.Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
$OutputEncoding = [System.Text.UTF8Encoding]::new($false)

$ClashModernRoot = Split-Path -Parent $PSScriptRoot
$BuildDir = Join-Path $ClashModernRoot ".build"
$DownloadsDir = Join-Path $BuildDir "downloads"

$RepoRoot = Split-Path -Parent $ClashModernRoot
. (Join-Path $RepoRoot '.build-tool/scripts/resolve-build-tool.lib.ps1')
$layout = Get-CfwBuildToolLayout -Root $RepoRoot
$AndroidSdk = if ($layout.AndroidSdk.Path) { $layout.AndroidSdk.Path } else { Join-Path $BuildDir "android-sdk" }
$CmdlineLatest = Join-Path $AndroidSdk "cmdline-tools\latest"
$SdkManager = Join-Path $CmdlineLatest "bin\sdkmanager.bat"

$JavaHomeCandidates = @(
    $layout.JdkHome.Path,
    (Join-Path $BuildDir "jdk/zulu-25"),
    "C:\Program Files\Zulu\zulu-25",
    "C:\Program Files\Zulu\zulu-21"
) | Where-Object { $_ }
$JavaHome = $JavaHomeCandidates | Where-Object { Test-Path (Join-Path $_ "bin\java.exe") } | Select-Object -First 1
if (-not $JavaHome) {
    throw "Zulu JDK (25 or 21) not found; expected one of: $($JavaHomeCandidates -join ', ')"
}

$env:JAVA_HOME = $JavaHome
$env:ANDROID_HOME = $AndroidSdk
$env:ANDROID_SDK_ROOT = $AndroidSdk
$env:PATH = "$(Join-Path $JavaHome 'bin');$(Join-Path $CmdlineLatest 'bin');$env:PATH"

New-Item -ItemType Directory -Force -Path $DownloadsDir, $AndroidSdk | Out-Null

$ZipUrl = "https://dl.google.com/android/repository/commandlinetools-win-11076708_latest.zip"
$ZipSha256 = "4d6931209eebb1bfb7c7e8b240a6a3cb3ab24479ea294f3539429574b1eec862"
$ZipPath = Join-Path $DownloadsDir "commandlinetools-win-11076708_latest.zip"

if (-not (Test-Path $SdkManager)) {
    $needsDownload = -not (Test-Path -LiteralPath $ZipPath)
    if (-not $needsDownload) {
        $cachedSha = (Get-FileHash -LiteralPath $ZipPath -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($cachedSha -ne $ZipSha256) {
            Write-Warning "[provision-android-sdk] Cached $ZipPath SHA-256 mismatch ($cachedSha), re-downloading."
            $needsDownload = $true
        }
    }
    if ($needsDownload) {
        Remove-Item -Force -LiteralPath $ZipPath -ErrorAction SilentlyContinue
        Write-Host "[provision-android-sdk] Downloading $ZipUrl -> $ZipPath"
        & curl.exe -fSL --retry 3 -o $ZipPath $ZipUrl
        if ($LASTEXITCODE -ne 0) {
            throw "curl download failed with exit code $LASTEXITCODE"
        }
    } else {
        Write-Host "[provision-android-sdk] Using verified cached $ZipPath"
    }
    $actualSha = (Get-FileHash -LiteralPath $ZipPath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actualSha -ne $ZipSha256) {
        Remove-Item -Force -LiteralPath $ZipPath -ErrorAction SilentlyContinue
        throw "commandlinetools zip SHA-256 mismatch: expected $ZipSha256, got $actualSha"
    }

    $TempExtract = Join-Path $DownloadsDir "_cmdline_extract"
    if (Test-Path $TempExtract) {
        Remove-Item -Recurse -Force $TempExtract
    }
    Write-Host "[provision-android-sdk] Extracting commandlinetools..."
    Expand-Archive -Path $ZipPath -DestinationPath $TempExtract -Force

    $ExtractedInner = Join-Path $TempExtract "cmdline-tools"
    if (-not (Test-Path $ExtractedInner)) {
        throw "Unexpected archive structure: $ExtractedInner not found"
    }

    if (Test-Path $CmdlineLatest) {
        Remove-Item -Recurse -Force $CmdlineLatest
    }
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $CmdlineLatest) | Out-Null
    Move-Item -Path $ExtractedInner -Destination $CmdlineLatest
    Remove-Item -Recurse -Force $TempExtract
} else {
    Write-Host "[provision-android-sdk] Reusing existing $SdkManager"
}

if (-not (Test-Path $SdkManager)) {
    throw "sdkmanager.bat not found at $SdkManager"
}

Write-Host "[provision-android-sdk] Accepting Android SDK licenses..."
$yesResponses = (@("y") * 30) -join "`n"
$yesResponses | & $SdkManager "--sdk_root=$AndroidSdk" --licenses | Out-Host
if ($LASTEXITCODE -ne 0) {
    throw "sdkmanager --licenses failed with exit code $LASTEXITCODE"
}

$packages = @(
    "platform-tools",
    "platforms;android-37.0",
    "build-tools;36.0.0",
    "ndk;30.0.16248370"
)

Write-Host "[provision-android-sdk] Installing SDK packages: $($packages -join ', ')"
& $SdkManager "--sdk_root=$AndroidSdk" @packages
if ($LASTEXITCODE -ne 0) {
    throw "sdkmanager package install failed with exit code $LASTEXITCODE"
}

Write-Host "[provision-android-sdk] Installed SDK packages:"
& $SdkManager "--sdk_root=$AndroidSdk" --list_installed
if ($LASTEXITCODE -ne 0) {
    throw "sdkmanager --list_installed failed with exit code $LASTEXITCODE"
}

$NdkLlvmBin = Join-Path $AndroidSdk "ndk\30.0.16248370\toolchains\llvm\prebuilt\windows-x86_64\bin"
$requiredBinaries = @(
    "llvm-ar.exe",
    "aarch64-linux-android21-clang.cmd",
    "armv7a-linux-androideabi21-clang.cmd",
    "x86_64-linux-android21-clang.cmd"
)

foreach ($bin in $requiredBinaries) {
    $full = Join-Path $NdkLlvmBin $bin
    if (-not (Test-Path $full)) {
        throw "Expected NDK binary missing: $full"
    }
    Write-Host "[provision-android-sdk] Verified $full"
}

Write-Host "[provision-android-sdk] Android SDK & NDK 30.0.16248370 provisioned successfully."
