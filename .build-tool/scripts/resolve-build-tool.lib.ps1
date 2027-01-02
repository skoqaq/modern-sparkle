#Requires -Version 7.0
$ErrorActionPreference = 'Stop'

function Get-CfwRepoRoot {
    param([string]$Start)
    if ($Start -and (Test-Path -LiteralPath (Join-Path $Start '.git'))) {
        return (Resolve-Path -LiteralPath $Start).Path
    }
    $here = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
    $cursor = $here
    for ($i = 0; $i -lt 8; $i++) {
        if (Test-Path -LiteralPath (Join-Path $cursor '.git')) {
            return (Resolve-Path -LiteralPath $cursor).Path
        }
        $parent = Split-Path -Parent $cursor
        if (-not $parent -or $parent -eq $cursor) { break }
        $cursor = $parent
    }
    throw 'Could not locate repository root (.git missing). Pass -RepoRoot explicitly.'
}

function Resolve-FirstExistingPath {
    param(
        [string[]]$Candidates,
        [string]$Label
    )
    foreach ($c in $Candidates) {
        if ($c -and (Test-Path -LiteralPath $c)) {
            return [ordered]@{
                Path   = (Resolve-Path -LiteralPath $c).Path
                Source = $c
                Label  = $Label
            }
        }
    }
    return [ordered]@{
        Path   = $null
        Source = $null
        Label  = $Label
    }
}

function Get-CfwBuildToolLayout {
    param([string]$Root)

    $bt = Join-Path $Root '.build-tool'
    $cn = Join-Path $Root 'ClashNative'
    $cm = Join-Path $Root 'ClashModern'

    $rustup = Resolve-FirstExistingPath @(
        (Join-Path $bt 'toolchains/rust/rustup'),
        (Join-Path $cm '.build/rustup'),
        (Join-Path $cn '.build/windows-sdk/rustup')
    ) 'rustup'
    $cargo = Resolve-FirstExistingPath @(
        (Join-Path $bt 'toolchains/rust/cargo'),
        (Join-Path $cm '.build/cargo'),
        (Join-Path $cn '.build/windows-sdk/cargo')
    ) 'cargo'

    $layout = [ordered]@{
        RepoRoot          = $Root
        BuildToolRoot     = $bt
        ProductBuildRoot  = Join-Path $Root '.build'
        Go                = Resolve-FirstExistingPath @(
            (Join-Path $bt 'toolchains/go'),
            (Join-Path $cn '.build/windows-sdk/go')
        ) 'go'
        FlutterRoot       = Resolve-FirstExistingPath @(
            (Join-Path $bt 'toolchains/flutter'),
            (Join-Path $cn '.build/windows-toolchain/sdk/flutter')
        ) 'flutter'
        RustupHome        = $rustup
        CargoHome         = $cargo
        # Android SDK / MSVC: keep repo legacy trees authoritative until a full junction
        # migration completes. Never resolve to C: Program Files or %LOCALAPPDATA% installs.
        AndroidSdk        = Resolve-FirstExistingPath @(
            (Join-Path $cm '.build/android-sdk')
        ) 'android-sdk'
        MsvcRoot          = Resolve-FirstExistingPath @(
            (Join-Path $cn '.build/msvc')
        ) 'msvc'
        InnoRoot          = Resolve-FirstExistingPath @(
            (Join-Path $bt 'toolchains/inno'),
            (Join-Path $Root '.build/inno')
        ) 'inno'
        JdkHome           = Resolve-FirstExistingPath @(
            (Join-Path $bt 'toolchains/jdk/zulu-25'),
            (Join-Path $cm '.build/jdk/zulu-25')
        ) 'jdk'
        ComponentsWindows = Resolve-FirstExistingPath @(
            (Join-Path $bt 'components/windows'),
            (Join-Path $cn '.build/components/windows')
        ) 'components-windows'
        GradleUserHome    = Resolve-FirstExistingPath @(
            (Join-Path $bt 'cache/gradle-home'),
            (Join-Path $cm '.build/gradle-home')
        ) 'gradle-home'
        GoModCache        = Resolve-FirstExistingPath @(
            (Join-Path $bt 'cache/go-mod'),
            (Join-Path $cm '.build/go-modcache'),
            (Join-Path $cn '.build/go-modcache')
        ) 'go-modcache'
        GoBuildCache      = Resolve-FirstExistingPath @(
            (Join-Path $bt 'cache/go-build'),
            (Join-Path $cm '.build/go-buildcache'),
            (Join-Path $cn '.build/go-cache')
        ) 'go-buildcache'
        PubCache          = Resolve-FirstExistingPath @(
            (Join-Path $bt 'cache/pub'),
            (Join-Path $cn '.build/pub-cache')
        ) 'pub-cache'
        CargoTargetCache  = Resolve-FirstExistingPath @(
            (Join-Path $bt 'cache/cargo-target'),
            (Join-Path $cm '.build/cargo-target')
        ) 'cargo-target'
        LinuxSdkRootWindows = [ordered]@{
            Path   = $null
            Source = 'WSL ext4 only; see manifests/toolchain-manifest.json policy.wslLinuxSdk'
            Label  = 'linux-sdk'
        }
    }

    if ($rustup.Path -and ($rustup.Path -replace '/', '\') -like '*\.build-tool\toolchains\rust\rustup') {
        $layout['RustAuthoritative'] = 'canonical'
    }
    elseif ($rustup.Path -and ($rustup.Path -replace '/', '\') -like '*\ClashModern\.build\rustup') {
        $layout['RustAuthoritative'] = 'modern'
    }
    else {
        $layout['RustAuthoritative'] = 'native-or-fallback'
    }

    return $layout
}

function Set-CfwBuildToolProcessEnv {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param($Layout)
    if (-not $PSCmdlet.ShouldProcess('process environment', 'Set CFW build tool environment variables')) {
        return
    }
    if ($Layout.RustupHome.Path) { $env:RUSTUP_HOME = $Layout.RustupHome.Path }
    if ($Layout.CargoHome.Path) { $env:CARGO_HOME = $Layout.CargoHome.Path }
    if ($Layout.Go.Path) {
        $env:GOROOT = $Layout.Go.Path
        $goBin = Join-Path $Layout.Go.Path 'bin'
        if (Test-Path -LiteralPath $goBin) {
            $env:PATH = "$goBin;$env:PATH"
        }
    }
    if ($Layout.JdkHome.Path) { $env:JAVA_HOME = $Layout.JdkHome.Path }
    if ($Layout.AndroidSdk.Path) {
        $env:ANDROID_HOME = $Layout.AndroidSdk.Path
        $env:ANDROID_SDK_ROOT = $Layout.AndroidSdk.Path
        $ndk = Join-Path $Layout.AndroidSdk.Path 'ndk/30.0.16248370'
        if (Test-Path -LiteralPath $ndk) { $env:ANDROID_NDK_HOME = $ndk }
    }
    if ($Layout.GradleUserHome.Path) { $env:GRADLE_USER_HOME = $Layout.GradleUserHome.Path }
    if ($Layout.InnoRoot.Path) { $env:INNO_SETUP_HOME = $Layout.InnoRoot.Path }
    if ($Layout.FlutterRoot.Path) { $env:FLUTTER_ROOT = $Layout.FlutterRoot.Path }
}

function Initialize-CfwBuildTool {
    param([string]$RepoRoot)
    $layout = Get-CfwBuildToolLayout -Root $RepoRoot
    Set-CfwBuildToolProcessEnv -Layout $layout
    return $layout
}