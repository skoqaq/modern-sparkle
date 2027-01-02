#Requires -Version 7.0
[CmdletBinding()]
param(
    [switch]$SkipTests,
    [switch]$SkipGo,
    [switch]$SkipRust,
    [switch]$SkipApk,
    [switch]$UniversalOnly,
    # Same-day upload sequence for the Play versionCode (yyyyMMdd*100+n).
    [ValidateRange(0, 99)]
    [int]$BuildSeq = 0,
    [string]$JavaHome = '',
    [string]$AndroidSdk = '',
    [string]$GoExe = '',
    [string]$FlutterTool = '',
    [string]$Version = '',
    [switch]$UseSystemRust,
    [switch]$AllowDebugSigning
)

$ErrorActionPreference = 'Stop'
[Console]::InputEncoding = [System.Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
$OutputEncoding = [System.Text.UTF8Encoding]::new($false)

$ClashModernRoot = Split-Path -Parent $PSScriptRoot
$RepoRoot = Split-Path -Parent $ClashModernRoot
. (Join-Path $RepoRoot 'ClashElectron\version.ps1')
. (Join-Path $RepoRoot '.build-tool/scripts/resolve-build-tool.lib.ps1')
$layout = Get-CfwBuildToolLayout -Root $RepoRoot
$Version = Get-CfwReleaseVersion $Version
if ($Version -notmatch '^([0-9]{4})\.([0-9]{2})(?:\.([0-9]+))?$') { throw "Unsupported release version: $Version" }
$ReleaseSemVer = "{0}.{1}.{2}" -f $Matches[1], [int]$Matches[2], $(if ($Matches[3]) { [int]$Matches[3] } else { 0 })
$pubspecLine = Select-String -LiteralPath (Join-Path $ClashModernRoot 'app/pubspec.yaml') -Pattern '^version:\s*(\S+)' | Select-Object -First 1
if (-not $pubspecLine -or $pubspecLine.Matches[0].Groups[1].Value.Split('+')[0] -ne $ReleaseSemVer) {
    throw "pubspec.yaml version does not match release $Version (expected $ReleaseSemVer)"
}

# Clean runners (GitHub Actions) provide JAVA_HOME / ANDROID_HOME / go / flutter on
# PATH; machines with the vendored JDK/SDK keep using those.
if (-not $JavaHome) {
    $javaCandidates = @(
        $layout.JdkHome.Path,
        (Join-Path $ClashModernRoot '.build/jdk/zulu-25'),
        $env:JAVA_HOME
    ) | Where-Object { $_ -and (Test-Path -LiteralPath $_) }
    $JavaHome = ($javaCandidates | Select-Object -First 1)
    if (-not $JavaHome) { $JavaHome = $layout.JdkHome.Path }
}
if (-not $AndroidSdk) {
    $sdkCandidates = @(
        $layout.AndroidSdk.Path,
        (Join-Path $ClashModernRoot '.build/android-sdk'),
        $env:ANDROID_HOME,
        $env:ANDROID_SDK_ROOT
    ) | Where-Object { $_ -and (Test-Path -LiteralPath $_) }
    $AndroidSdk = ($sdkCandidates | Select-Object -First 1)
    if (-not $AndroidSdk) {
        $AndroidSdk = if ($layout.AndroidSdk.Path) { $layout.AndroidSdk.Path } else { Join-Path $ClashModernRoot '.build/android-sdk' }
    }
}
$NdkRoot = Join-Path $AndroidSdk 'ndk/30.0.16248370'
# NDK host tag and tool suffixes: Windows prebuilts wrap clang in .cmd
# scripts and name the LLVM tools *.exe; Linux prebuilts are plain files.
$NdkHostTag = if ($IsWindows) { 'windows-x86_64' } elseif ($IsLinux) { 'linux-x86_64' } else { throw 'Android builds must run on a Windows or Linux host' }
$ExeSuffix = if ($IsWindows) { '.exe' } else { '' }
$ClangSuffix = if ($IsWindows) { '.cmd' } else { '' }
$NdkLlvmBin = Join-Path $NdkRoot "toolchains/llvm/prebuilt/$NdkHostTag/bin"

$GoExeVendored = if ($layout.Go.Path) { Join-Path $layout.Go.Path 'bin/go.exe' } else { Join-Path $RepoRoot 'ClashNative/.build/windows-sdk/go/bin/go.exe' }
if (-not $GoExe) {
    $GoExe = if (Test-Path -LiteralPath $GoExeVendored) { $GoExeVendored } else { 'go' }
}
$GoModCache = if ($layout.GoModCache.Path) { $layout.GoModCache.Path } else { Join-Path $ClashModernRoot '.build/go-modcache' }
$GoPath = Join-Path $ClashModernRoot '.build/gopath'
$GoCache = if ($layout.GoBuildCache.Path) { $layout.GoBuildCache.Path } else { Join-Path $ClashModernRoot '.build/go-buildcache' }

$RustupHome = if ($layout.RustupHome.Path) { $layout.RustupHome.Path } else { Join-Path $ClashModernRoot '.build/rustup' }
$CargoHome = if ($layout.CargoHome.Path) { $layout.CargoHome.Path } else { Join-Path $ClashModernRoot '.build/cargo' }
$TargetDir = Join-Path $ClashModernRoot 'target'
$GradleUserHome = if ($layout.GradleUserHome.Path) { $layout.GradleUserHome.Path } else { Join-Path $ClashModernRoot '.build/gradle-home' }
$FlutterVendored = if ($IsWindows -and $layout.FlutterRoot.Path) { Join-Path $layout.FlutterRoot.Path 'bin/flutter.bat' } else { $null }
$Flutter = if ($FlutterTool) { $FlutterTool }
           elseif ($FlutterVendored -and (Test-Path -LiteralPath $FlutterVendored)) { $FlutterVendored }
           else { 'flutter' }
$JniLibsRoot = Join-Path $ClashModernRoot 'app/android/app/src/main/jniLibs'
$DistDir = Join-Path $RepoRoot 'dist/ClashModern'

foreach ($required in @($JavaHome, $AndroidSdk, $NdkLlvmBin)) {
    if (!(Test-Path -LiteralPath $required)) {
        throw "Required toolchain path missing: $required"
    }
}
if (-not (Test-Path -LiteralPath $GoExe) -and -not (Get-Command $GoExe -ErrorAction SilentlyContinue)) {
    throw "Go toolchain not found: $GoExe"
}

if (-not $UseSystemRust) {
    Set-CfwBuildToolProcessEnv -Layout $layout
    $env:RUSTUP_HOME = $RustupHome
    $env:CARGO_HOME = $CargoHome
}
# Explicit -JavaHome/-AndroidSdk (or resolved defaults) win over the layout env.
$env:JAVA_HOME = $JavaHome
$env:ANDROID_HOME = $AndroidSdk
$env:ANDROID_SDK_ROOT = $AndroidSdk
$env:ANDROID_NDK_HOME = $NdkRoot
$env:GRADLE_USER_HOME = $GradleUserHome
# GitHub Actions restore setup-go's default caches; redirecting GOCACHE or
# GOMODCACHE into .build makes every release rebuild Go and mihomo from scratch.
$UseRepoGoCache = $env:GITHUB_ACTIONS -ne 'true'
if ($UseRepoGoCache) {
    $env:GOMODCACHE = $GoModCache
    $env:GOPATH = $GoPath
    $env:GOCACHE = $GoCache
}
# Flutter/dart on Windows must not inherit a WSL HOME or PUB_CACHE
# (`/home/sako/.cache/pub` makes cnativeapi's build hook fail).
if ($IsWindows) {
    if ([string]::IsNullOrWhiteSpace($env:USERPROFILE) -eq $false) {
        if ($env:HOME -match '^/' -or $env:HOME -eq '/home/sako') {
            $env:HOME = $env:USERPROFILE
        }
    }
    $env:PUB_CACHE = if ($layout.PubCache.Path) {
        $layout.PubCache.Path
    } else {
        Join-Path $env:LOCALAPPDATA 'Pub/Cache'
    }
}
$PathSep = if ($IsWindows) { ';' } else { ':' }
$rustBin = if ($UseSystemRust) { '' } else { "$(Join-Path $CargoHome 'bin')$PathSep" }
$env:PATH = "$(Join-Path $JavaHome 'bin')$PathSep$rustBin$NdkLlvmBin$PathSep$env:PATH"

New-Item -ItemType Directory -Force -Path $GradleUserHome, $JniLibsRoot, $DistDir | Out-Null
if ($UseRepoGoCache) {
    New-Item -ItemType Directory -Force -Path $GoModCache, $GoPath, $GoCache | Out-Null
}

function Invoke-Checked {
    param([string]$Tool, [string[]]$Arguments)
    & $Tool @Arguments
    if ($LASTEXITCODE) { throw "$Tool $($Arguments -join ' ') failed ($LASTEXITCODE)" }
}

function Assert-SixteenKiBAlignment {
    # Android 15+ devices with 16 KiB pages refuse to dlopen objects whose
    # LOAD segments are only 4096-aligned. Every shipped Android .so must pass.
    param([string]$SoPath, [string]$ReadElf)
    foreach ($line in (& $ReadElf -l $SoPath | Select-String 'LOAD')) {
        $align = [Convert]::ToInt64(($line.Line -split '\s+')[-1].TrimEnd('L'), 16)
        if ($align -lt 16384) {
            throw "$SoPath LOAD segment alignment is $align; 16 KiB page devices need >= 16384"
        }
    }
}

# 1. Build Go libclash.so (mihomo v1.19.36) for Android ABIs
if (-not $SkipGo) {
    $androidCoreDir = Join-Path $ClashModernRoot 'android-core'
    Push-Location $androidCoreDir
    try {
        if (-not $SkipTests) {
            Write-Host '[build-android] Running go test ./... in android-core...'
            $prevCgo = $env:CGO_ENABLED
            $prevGoos = $env:GOOS
            $prevGoarch = $env:GOARCH
            try {
                $env:CGO_ENABLED = '0'
                if ($IsWindows) {
                    # A foreign GOOS cannot execute the test binary, so pin the
                    # host pair; on Linux the host defaults already match.
                    $env:GOOS = 'windows'
                    $env:GOARCH = 'amd64'
                }
                Invoke-Checked $GoExe @('test', '-v', './...')
            } finally {
                $env:CGO_ENABLED = $prevCgo
                $env:GOOS = $prevGoos
                $env:GOARCH = $prevGoarch
            }
        }

        $goTargets = @(
            @{ Abi = 'arm64-v8a';   GoArch = 'arm64'; GoArm = '';  Clang = 'aarch64-linux-android21-clang' },
            @{ Abi = 'armeabi-v7a'; GoArch = 'arm';   GoArm = '7'; Clang = 'armv7a-linux-androideabi21-clang' },
            @{ Abi = 'x86_64';      GoArch = 'amd64'; GoArm = '';  Clang = 'x86_64-linux-android21-clang' }
        )

        foreach ($t in $goTargets) {
            $abiDir = Join-Path $JniLibsRoot $t.Abi
            New-Item -ItemType Directory -Force -Path $abiDir | Out-Null
            $outSo = Join-Path $abiDir 'libclash.so'
            $cc = Join-Path $NdkLlvmBin ($t.Clang + $ClangSuffix)
            if (!(Test-Path -LiteralPath $cc)) { throw "NDK clang missing: $cc" }

            Write-Host "[build-android] Building libclash.so for $($t.Abi) (GOARCH=$($t.GoArch))..."
            $env:CGO_ENABLED = '1'
            $env:GOOS = 'android'
            $env:GOARCH = $t.GoArch
            if ($t.GoArm) { $env:GOARM = $t.GoArm } else { Remove-Item Env:GOARM -ErrorAction SilentlyContinue }
            $env:CC = $cc
            $env:CXX = $cc -replace '-clang(\.cmd)?$', '-clang++$1'

            Invoke-Checked $GoExe @(
                'build',
                '-trimpath',
                '-buildmode=c-shared',
                # CMFA tag: VpnService owns routing and excludes the dashboard
                # package; without it mihomo's sing-tun tries to read
                # /data/system/packages.xml (permission denied) and TUN fails.
                '-tags', 'cmfa',
                # 16 KiB page devices (Android 15+ on Pixel 8/9 and newer) refuse
                # to dlopen 4096-aligned shared objects; Google requires 16384.
                '-ldflags', '-s -w -X github.com/metacubex/mihomo/constant.Version=v1.19.36 -extldflags -Wl,-z,max-page-size=16384',
                '-o', $outSo,
                '.'
            )
            $header = Join-Path $abiDir 'libclash.h'
            if (Test-Path -LiteralPath $header) { Remove-Item -LiteralPath $header -Force }
            Assert-SixteenKiBAlignment -SoPath $outSo -ReadElf (Join-Path $NdkLlvmBin "llvm-readelf$ExeSuffix")
            $sz = (Get-Item -LiteralPath $outSo).Length
            Write-Host ("[build-android]   -> $outSo ({0:N2} MiB)" -f ($sz / 1MB))
        }
    } finally {
        Remove-Item Env:CGO_ENABLED, Env:GOOS, Env:GOARCH, Env:GOARM, Env:CC, Env:CXX -ErrorAction SilentlyContinue
        Pop-Location
    }
}

# 2. Build Rust libclashmodern_core.so for Android ABIs (with NDK 27 env vars for `ring`)
if (-not $SkipRust) {
    # MSVC only matters when the vendored Windows Rust compiles host build
    # scripts; Linux hosts and -UseSystemRust use the host toolchain.
    if ($IsWindows) {
        & (Join-Path $PSScriptRoot 'import-msvc.ps1')
    }
    if (-not $UseSystemRust) {
        if (!(Test-Path -LiteralPath (Join-Path $RustupHome 'settings.toml')) -or !(Test-Path -LiteralPath (Join-Path $CargoHome "bin/cargo$ExeSuffix"))) {
            & (Join-Path $PSScriptRoot 'provision-rust.ps1')
            if ($LASTEXITCODE) { throw "provision-rust.ps1 failed ($LASTEXITCODE)" }
        }
    }

    $llvmAr = Join-Path $NdkLlvmBin "llvm-ar$ExeSuffix"
    $llvmStrip = Join-Path $NdkLlvmBin "llvm-strip$ExeSuffix"
    if (!(Test-Path -LiteralPath $llvmAr)) { throw "NDK llvm-ar missing: $llvmAr" }

    $rustTargets = @(
        @{ Abi = 'arm64-v8a';   Triple = 'aarch64-linux-android';   EnvSuffix = 'aarch64_linux_android';   LinkerEnv = 'CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER';   Clang = 'aarch64-linux-android21-clang' },
        @{ Abi = 'armeabi-v7a'; Triple = 'armv7-linux-androideabi'; EnvSuffix = 'armv7_linux_androideabi'; LinkerEnv = 'CARGO_TARGET_ARMV7_LINUX_ANDROIDEABI_LINKER'; Clang = 'armv7a-linux-androideabi21-clang' },
        @{ Abi = 'x86_64';      Triple = 'x86_64-linux-android';    EnvSuffix = 'x86_64_linux_android';    LinkerEnv = 'CARGO_TARGET_X86_64_LINUX_ANDROID_LINKER';    Clang = 'x86_64-linux-android21-clang' }
    )

    $MaxBytes = 12 * 1024 * 1024
    Push-Location $ClashModernRoot
    try {
        foreach ($rt in $rustTargets) {
            $cc = Join-Path $NdkLlvmBin ($rt.Clang + $ClangSuffix)
            if (!(Test-Path -LiteralPath $cc)) { throw "NDK clang missing: $cc" }

            [Environment]::SetEnvironmentVariable("CC_$($rt.EnvSuffix)", $cc, 'Process')
            [Environment]::SetEnvironmentVariable("AR_$($rt.EnvSuffix)", $llvmAr, 'Process')
            [Environment]::SetEnvironmentVariable($rt.LinkerEnv, $cc, 'Process')
            # 16 KiB page alignment, matching the Go build (see above).
            $env:RUSTFLAGS = '-C link-arg=-Wl,-z,max-page-size=16384'

            Write-Host "[build-android] Building libclashmodern_core.so for $($rt.Abi) ($($rt.Triple))..."
            Invoke-Checked 'cargo' @(
                'build',
                '--locked',
                '--release',
                '--target', $rt.Triple,
                '-p', 'clashmodern_core',
                '--target-dir', $TargetDir
            )

            $builtSo = Join-Path $TargetDir "$($rt.Triple)/release/libclashmodern_core.so"
            if (!(Test-Path -LiteralPath $builtSo)) { throw "Missing $builtSo" }

            $abiDir = Join-Path $JniLibsRoot $rt.Abi
            New-Item -ItemType Directory -Force -Path $abiDir | Out-Null
            $destSo = Join-Path $abiDir 'libclashmodern_core.so'
            Copy-Item -LiteralPath $builtSo -Destination $destSo -Force
            if (Test-Path -LiteralPath $llvmStrip) {
                & $llvmStrip --strip-unneeded $destSo
            }

            $sz = (Get-Item -LiteralPath $destSo).Length
            Write-Host ("[build-android]   -> $destSo ({0:N2} MiB)" -f ($sz / 1MB))
            Assert-SixteenKiBAlignment -SoPath $destSo -ReadElf (Join-Path $NdkLlvmBin "llvm-readelf$ExeSuffix")
            if ($sz -gt $MaxBytes) {
                throw "libclashmodern_core.so ($($rt.Abi)) exceeds 12 MiB guardrail ($sz > $MaxBytes)"
            }
        }
    } finally {
        Pop-Location
    }
}

# 3. Build Flutter Android APK(s)
if (-not $SkipApk) {
    if (-not (Test-Path -LiteralPath $Flutter) -and -not (Get-Command $Flutter -ErrorAction SilentlyContinue)) { throw "Flutter not found at $Flutter" }
    Push-Location (Join-Path $ClashModernRoot 'app')
    $prevAllowDebugSigning = $env:CFW_ALLOW_DEBUG_RELEASE_SIGNING
    if ($AllowDebugSigning) {
        $env:CFW_ALLOW_DEBUG_RELEASE_SIGNING = '1'
    }
    try {
        Write-Host '[build-android] Running flutter pub get...'
        Invoke-Checked $Flutter @('pub', 'get', '--enforce-lockfile')

        $gitSha = ''
        if (Get-Command git -ErrorAction SilentlyContinue) {
            $gitSha = (& git -C $RepoRoot rev-parse --short=7 HEAD 2>$null | Out-String).Trim()
            if ($LASTEXITCODE -ne 0) { $gitSha = '' }
        }
        $dartDefines = if ($gitSha) { @("--dart-define=CM_GIT_SHA=$gitSha") } else { @() }
        # Google Play requires a monotonically increasing versionCode and
        # rejects reusing one. Scheme: yyyyMMdd*100+n, where n is the same-day
        # upload sequence (-BuildSeq 0..99, default 0). Still below Play's
        # 2,100,000,000 ceiling for every plausible release date, and strictly
        # above the old yyyyMMdd codes.
        $buildNumber = [int](Get-Date -Format 'yyyyMMdd') * 100 + $BuildSeq
        $numberArgs = @("--build-number=$buildNumber", "--build-name=$ReleaseSemVer")

        if (-not $UniversalOnly) {
            Write-Host '[build-android] Building split-per-abi release APKs...'
            Invoke-Checked $Flutter (@('build', 'apk', '--release', '--no-pub', '--split-per-abi') + $dartDefines + $numberArgs)
        }

        Write-Host '[build-android] Building universal release APK...'
        Invoke-Checked $Flutter (@('build', 'apk', '--release', '--no-pub') + $dartDefines + $numberArgs)
    } finally {
        $env:CFW_ALLOW_DEBUG_RELEASE_SIGNING = $prevAllowDebugSigning
        Pop-Location
    }

    $apkOutDir = Join-Path $ClashModernRoot 'app/build/app/outputs/flutter-apk'
    $universalSrc = Join-Path $apkOutDir 'app-release.apk'
    if (!(Test-Path -LiteralPath $universalSrc)) { throw "Missing universal APK: $universalSrc" }

    $universalDest = Join-Path $DistDir "ModernSparkle-$Version-android-universal.apk"
    Copy-Item -LiteralPath $universalSrc -Destination $universalDest -Force
    $sha = (Get-FileHash -LiteralPath $universalDest -Algorithm SHA256).Hash.ToLowerInvariant()
    $sha512 = (Get-FileHash -LiteralPath $universalDest -Algorithm SHA512).Hash.ToLowerInvariant()
    Set-Content -LiteralPath "$universalDest.sha256" -Value "$sha  $(Split-Path $universalDest -Leaf)" -Encoding utf8NoBOM
    Set-Content -LiteralPath "$universalDest.sha512" -Value "$sha512  $(Split-Path $universalDest -Leaf)" -Encoding utf8NoBOM
    Write-Host "[build-android] Universal APK: $universalDest"

    if (-not $UniversalOnly) {
        foreach ($abi in @('arm64-v8a', 'armeabi-v7a', 'x86_64')) {
            $splitSrc = Join-Path $apkOutDir "app-$abi-release.apk"
            if (Test-Path -LiteralPath $splitSrc) {
                $splitDest = Join-Path $DistDir "ModernSparkle-$Version-android-$abi.apk"
                Copy-Item -LiteralPath $splitSrc -Destination $splitDest -Force
                $sSha = (Get-FileHash -LiteralPath $splitDest -Algorithm SHA256).Hash.ToLowerInvariant()
                $sSha512 = (Get-FileHash -LiteralPath $splitDest -Algorithm SHA512).Hash.ToLowerInvariant()
                Set-Content -LiteralPath "$splitDest.sha256" -Value "$sSha  $(Split-Path $splitDest -Leaf)" -Encoding utf8NoBOM
                Set-Content -LiteralPath "$splitDest.sha512" -Value "$sSha512  $(Split-Path $splitDest -Leaf)" -Encoding utf8NoBOM
                Write-Host "[build-android] Split APK ($abi): $splitDest"
            }
        }
    }
}
