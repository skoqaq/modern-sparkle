#Requires -Version 7.0
[CmdletBinding()]
param(
    [switch]$SkipTests,
    [switch]$SkipFlutter,
    [switch]$Package,
    [switch]$SkipSign,
    [string]$FlutterTool = '',
    [string]$MsvcVarsPath = '',
    [switch]$UseSystemRust
)

$ErrorActionPreference = 'Stop'
[Console]::InputEncoding = [System.Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
$OutputEncoding = [System.Text.UTF8Encoding]::new($false)

$ClashModernRoot = Split-Path -Parent $PSScriptRoot
$RepoRoot = Split-Path -Parent $ClashModernRoot
. (Join-Path $RepoRoot '.build-tool/scripts/resolve-build-tool.lib.ps1')
$layout = Get-CfwBuildToolLayout -Root $RepoRoot
$FlutterVendored = if ($layout.FlutterRoot.Path) { Join-Path $layout.FlutterRoot.Path 'bin\flutter.bat' } else { $null }
$RustupHome = if ($layout.RustupHome.Path) { $layout.RustupHome.Path } else { Join-Path $ClashModernRoot '.build\rustup' }
$CargoHome = if ($layout.CargoHome.Path) { $layout.CargoHome.Path } else { Join-Path $ClashModernRoot '.build\cargo' }
$TargetDir = Join-Path $ClashModernRoot 'target'
$ComponentsOut = Join-Path $ClashModernRoot '.build\components\windows'
$UpstreamComponents = Join-Path $ClashModernRoot '.build\components\windows-upstream'
$NativeComponents = if (Test-Path -LiteralPath (Join-Path $UpstreamComponents 'mihomo.exe')) {
    $UpstreamComponents
} elseif ($layout.ComponentsWindows.Path) {
    $layout.ComponentsWindows.Path
} else {
    throw "Missing upstream components. Provide mihomo.exe, Country.mmdb, wintun.dll under $UpstreamComponents"
}

# Clean runners (GitHub Actions) put Flutter/rustup on PATH and locate MSVC via
# vswhere; machines with the vendored ClashNative toolchains keep using them.
$Flutter = if ($FlutterTool) { $FlutterTool }
           elseif ($FlutterVendored -and (Test-Path -LiteralPath $FlutterVendored)) { $FlutterVendored }
           else { 'flutter' }

if (-not $UseSystemRust) {
    if (!(Test-Path -LiteralPath (Join-Path $RustupHome 'settings.toml')) -or !(Test-Path -LiteralPath (Join-Path $CargoHome 'bin\cargo.exe'))) {
        & (Join-Path $PSScriptRoot 'provision-rust.ps1')
        if ($LASTEXITCODE) { throw "provision-rust.ps1 failed ($LASTEXITCODE)" }
    }
}

& (Join-Path $PSScriptRoot 'import-msvc.ps1') -MsvcVarsPath $MsvcVarsPath

if (-not $UseSystemRust) {
    Set-CfwBuildToolProcessEnv -Layout $layout
    $env:RUSTUP_HOME = $RustupHome
    $env:CARGO_HOME = $CargoHome
    $env:PATH = "$(Join-Path $CargoHome 'bin');$env:PATH"
}

function Invoke-Checked {
    param([string]$Tool, [string[]]$Arguments)
    & $Tool @Arguments
    if ($LASTEXITCODE) { throw "$Tool $($Arguments -join ' ') failed ($LASTEXITCODE)" }
}

Push-Location $ClashModernRoot
try {
    if (-not $SkipTests) {
        Write-Host '[build-windows] Running cargo test --locked...'
        Invoke-Checked 'cargo' @('test', '--locked', '--target-dir', $TargetDir)
    }

    Write-Host '[build-windows] Building clashmodern_core and clashmodern-service (release)...'
    Invoke-Checked 'cargo' @('build', '--locked', '--release', '-p', 'clashmodern_core', '-p', 'clashmodern-service', '--target-dir', $TargetDir)
} finally {
    Pop-Location
}

$CoreDll = Join-Path $TargetDir 'release\clashmodern_core.dll'
$ServiceExe = Join-Path $TargetDir 'release\clashmodern-service.exe'
if (!(Test-Path -LiteralPath $CoreDll)) { throw "Missing $CoreDll" }
if (!(Test-Path -LiteralPath $ServiceExe)) { throw "Missing $ServiceExe" }

$MaxBytes = 12 * 1024 * 1024
$dllSize = (Get-Item -LiteralPath $CoreDll).Length
Write-Host ("[build-windows] clashmodern_core.dll size: {0:N2} MiB ($dllSize bytes)" -f ($dllSize / 1MB))
if ($dllSize -gt $MaxBytes) {
    throw "clashmodern_core.dll exceeds 12 MiB guardrail ($dllSize > $MaxBytes)"
}

New-Item -ItemType Directory -Force -Path $ComponentsOut | Out-Null
Copy-Item -LiteralPath $CoreDll -Destination $ComponentsOut -Force
Copy-Item -LiteralPath $ServiceExe -Destination $ComponentsOut -Force
foreach ($name in 'mihomo.exe', 'Country.mmdb', 'wintun.dll') {
    $src = Join-Path $NativeComponents $name
    if (!(Test-Path -LiteralPath $src)) { throw "Missing upstream component: $src" }
    Copy-Item -LiteralPath $src -Destination $ComponentsOut -Force
}

$ReleaseDir = Join-Path $ClashModernRoot 'app\build\windows\x64\runner\Release'
if (-not $SkipFlutter) {
    if (-not (Test-Path -LiteralPath $Flutter) -and -not (Get-Command $Flutter -ErrorAction SilentlyContinue)) { throw "Flutter not found at $Flutter" }
    Push-Location (Join-Path $ClashModernRoot 'app')
    try {
        Write-Host '[build-windows] Running flutter pub get...'
        Invoke-Checked $Flutter @('pub', 'get', '--enforce-lockfile')
        Write-Host '[build-windows] Running flutter build windows --release...'
        $gitSha = ''
        if (Get-Command git -ErrorAction SilentlyContinue) {
            $gitSha = (& git -C $RepoRoot rev-parse --short=7 HEAD 2>$null | Out-String).Trim()
            if ($LASTEXITCODE -ne 0) { $gitSha = '' }
        }
        $buildArgs = @('build', 'windows', '--release', '--no-pub')
        if ($gitSha) {
            $buildArgs += "--dart-define=CM_GIT_SHA=$gitSha"
        }
        Invoke-Checked $Flutter $buildArgs
    } finally {
        Pop-Location
    }

    if (Test-Path -LiteralPath $ReleaseDir) {
        Copy-Item -LiteralPath $CoreDll -Destination $ReleaseDir -Force
        $releaseNative = Join-Path $ReleaseDir 'native'
        New-Item -ItemType Directory -Force -Path $releaseNative | Out-Null
        $staleNativeCore = Join-Path $releaseNative 'clashmodern_core.dll'
        if (Test-Path -LiteralPath $staleNativeCore) { Remove-Item -LiteralPath $staleNativeCore -Force }
        foreach ($name in 'clashmodern-service.exe', 'mihomo.exe', 'Country.mmdb', 'wintun.dll') {
            Copy-Item -LiteralPath (Join-Path $ComponentsOut $name) -Destination $releaseNative -Force
        }
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'service.ps1') -Destination $releaseNative -Force
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'general-windows.ps1') -Destination $releaseNative -Force
    }
}

if ($Package) {
    & (Join-Path $PSScriptRoot 'package-windows.ps1') -Components $ComponentsOut -SkipSign:$SkipSign
    if ($LASTEXITCODE) { throw "package-windows.ps1 failed ($LASTEXITCODE)" }
}
