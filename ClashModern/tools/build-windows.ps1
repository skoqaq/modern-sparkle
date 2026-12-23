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
$FlutterVendored = Join-Path $RepoRoot 'ClashNative\.build\windows-toolchain\sdk\flutter\bin\flutter.bat'
$MsvcVarsVendored = Join-Path $RepoRoot 'ClashNative\.build\msvc\VC\Auxiliary\Build\vcvars64.bat'
$RustupHome = Join-Path $ClashModernRoot '.build\rustup'
$CargoHome = Join-Path $ClashModernRoot '.build\cargo'
$TargetDir = Join-Path $ClashModernRoot 'target'
$ComponentsOut = Join-Path $ClashModernRoot '.build\components\windows'
$NativeComponents = Join-Path $RepoRoot 'ClashNative\.build\components\windows'

# Clean runners (GitHub Actions) put Flutter/rustup on PATH and locate MSVC via
# vswhere; machines with the vendored ClashNative toolchains keep using them.
$Flutter = if ($FlutterTool) { $FlutterTool }
           elseif (Test-Path -LiteralPath $FlutterVendored) { $FlutterVendored }
           else { 'flutter' }

if (-not $UseSystemRust) {
    if (!(Test-Path -LiteralPath (Join-Path $RustupHome 'settings.toml')) -or !(Test-Path -LiteralPath (Join-Path $CargoHome 'bin\cargo.exe'))) {
        & (Join-Path $PSScriptRoot 'provision-rust.ps1')
        if ($LASTEXITCODE) { throw "provision-rust.ps1 failed ($LASTEXITCODE)" }
    }
}

if ($MsvcVarsPath) {
    $MsvcVars = $MsvcVarsPath
} elseif (Test-Path -LiteralPath $MsvcVarsVendored) {
    $MsvcVars = $MsvcVarsVendored
} else {
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    $MsvcVars = ''
    if (Test-Path -LiteralPath $vswhere) {
        $installPath = (& $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath 2>$null | Select-Object -First 1)
        if ($installPath) {
            $candidate = Join-Path $installPath 'VC\Auxiliary\Build\vcvars64.bat'
            if (Test-Path -LiteralPath $candidate) { $MsvcVars = $candidate }
        }
    }
    if (-not $MsvcVars) { $MsvcVars = $MsvcVarsVendored }
}

if (!(Test-Path -LiteralPath $MsvcVars)) {
    throw "MSVC vcvars64.bat not found at $MsvcVars"
}

Write-Host '[build-windows] Importing MSVC x64 environment...'
$vcvarsDir = Split-Path -Parent $MsvcVars
Push-Location $vcvarsDir
try {
    $envLines = & cmd.exe /d /s /c "vcvars64.bat >nul 2>&1 && set"
    if ($LASTEXITCODE) { throw "vcvars64.bat failed ($LASTEXITCODE)" }
} finally {
    Pop-Location
}
foreach ($line in $envLines) {
    $idx = $line.IndexOf('=')
    if ($idx -gt 0) {
        $k = $line.Substring(0, $idx)
        $v = $line.Substring($idx + 1)
        [Environment]::SetEnvironmentVariable($k, $v, 'Process')
    }
}

if (-not $UseSystemRust) {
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
        $buildArgs = @('build', 'windows', '--release')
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
        foreach ($name in 'clashmodern-service.exe', 'mihomo.exe', 'Country.mmdb', 'wintun.dll') {
            Copy-Item -LiteralPath (Join-Path $ComponentsOut $name) -Destination $releaseNative -Force
        }
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'service.ps1') -Destination $releaseNative -Force
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'general-windows.ps1') -Destination $releaseNative -Force
    }
}

if ($Package) {
    & (Join-Path $PSScriptRoot 'package-windows.ps1') -SkipSign:$SkipSign
    if ($LASTEXITCODE) { throw "package-windows.ps1 failed ($LASTEXITCODE)" }
}
