#Requires -Version 7.0
<#
.SYNOPSIS
  Verify vendored toolchain layout, versions, component hashes, and Rust targets.
#>
[CmdletBinding()]
param(
    [string]$RepoRoot = '',
    [switch]$SkipPathLength,
    [switch]$AllowMissingJdk
)

$ErrorActionPreference = 'Stop'

function Write-Check {
    param([string]$Tool, [string]$Command, [string]$Result, [string]$Log)
    [PSCustomObject]@{
        Tool    = $Tool
        Command = $Command
        Result  = $Result
        Log     = $Log
    }
}

function Test-PathLength {
    param([string]$Path, [int]$Limit = 259)
    if (-not $Path) { return $true }
    return $Path.Length -le $Limit
}

$checks = [System.Collections.Generic.List[object]]::new()
$failures = 0
$blocked = 0

. (Join-Path $PSScriptRoot 'resolve-build-tool.lib.ps1')
if (-not $RepoRoot) {
    $RepoRoot = Get-CfwRepoRoot -Start $PSScriptRoot
}
else {
    $RepoRoot = (Resolve-Path -LiteralPath $RepoRoot).Path
}

$manifestPath = Join-Path $RepoRoot '.build-tool/manifests/toolchain-manifest.json'
if (-not (Test-Path -LiteralPath $manifestPath)) {
    throw "Missing manifest: $manifestPath"
}
$manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
$layout = Get-CfwBuildToolLayout -Root $RepoRoot

function Normalize-CheckPath {
    param([string]$Path)
    if (-not $Path) { return '' }
    return [IO.Path]::GetFullPath($Path).TrimEnd('\', '/')
}

function Get-ReparseTarget {
    param([string]$Path)
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if (-not $item -or -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        return $null
    }
    $target = $item.Target | Select-Object -First 1
    if (-not $target) { return $null }
    return Normalize-CheckPath $target
}

foreach ($key in @('Go', 'FlutterRoot', 'RustupHome', 'CargoHome', 'ComponentsWindows', 'InnoRoot', 'JdkHome', 'MsvcRoot', 'AndroidSdk')) {
    $entry = $layout[$key]
    if ($entry.Path) {
        $via = if ($entry.Source) { $entry.Source } else { 'n/a' }
        $checks.Add((Write-Check 'effective-path' $key 'INFO' "$($entry.Path) (via $via)"))
    }
}

# Migrated toolchains must resolve from canonical .build-tool, never silently
# from a legacy path or a deferred placeholder.
$canonicalExpectations = [ordered]@{
    Go                = '.build-tool/toolchains/go'
    FlutterRoot       = '.build-tool/toolchains/flutter'
    RustupHome        = '.build-tool/toolchains/rust/rustup'
    CargoHome         = '.build-tool/toolchains/rust/cargo'
    ComponentsWindows = '.build-tool/components/windows'
    InnoRoot          = '.build-tool/toolchains/inno'
    JdkHome           = '.build-tool/toolchains/jdk/zulu-25'
}
foreach ($key in $canonicalExpectations.Keys) {
    $expected = Normalize-CheckPath (Join-Path $RepoRoot $canonicalExpectations[$key])
    $entry = $layout[$key]
    $actual = Normalize-CheckPath $entry.Path
    if ($key -eq 'JdkHome' -and $AllowMissingJdk -and -not $actual) {
        $checks.Add((Write-Check 'resolve' "$key canonical source" 'WARN' "missing; allowed by -AllowMissingJdk (expected=$expected)"))
        continue
    }
    if ($actual -and $actual -eq $expected) {
        $checks.Add((Write-Check 'resolve' "$key canonical source" 'PASS' $actual))
    }
    else {
        $checks.Add((Write-Check 'resolve' "$key canonical source" 'FAIL' "expected=$expected actual=$actual source=$($entry.Source)"))
        $failures++
    }
}

# --- Legacy junction path smoke tests (must work before canonical-only scripts land) ---
$legacyMihomo = Join-Path $RepoRoot 'ClashNative/.build/components/windows/mihomo.exe'
if (Test-Path -LiteralPath $legacyMihomo) {
    $lv = (& $legacyMihomo -v 2>&1 | Select-Object -First 1 | Out-String).Trim()
    $lok = $lv -match $manifest.pin.mihomo
    $checks.Add((Write-Check 'junction' 'legacy mihomo.exe -v' ($(if ($lok) { 'PASS' } else { 'FAIL' })) $lv))
    if (-not $lok) { $failures++ }
}
else {
    $checks.Add((Write-Check 'junction' 'legacy mihomo.exe -v' 'FAIL' "missing $legacyMihomo"))
    $failures++
}

$legacyIscc = Join-Path $RepoRoot '.build/inno/compiler/ISCC.exe'
if (Test-Path -LiteralPath $legacyIscc) {
    $null = & $legacyIscc '/?' 2>&1
    $iok = $LASTEXITCODE -eq 0 -or $LASTEXITCODE -eq 1
    $checks.Add((Write-Check 'junction' 'legacy ISCC.exe /?' ($(if ($iok) { 'PASS' } else { 'FAIL' })) $legacyIscc))
    if (-not $iok) { $failures++ }
}
else {
    $checks.Add((Write-Check 'junction' 'legacy ISCC.exe /?' 'FAIL' "missing $legacyIscc"))
    $failures++
}

# --- Manifest path sanity (migrated canonical vs deferred legacy) ---
foreach ($tool in $manifest.tools) {
    if ($tool.status -eq 'deferred') {
        $legacyRel = if ($tool.legacyPath) { $tool.legacyPath } else { $null }
        if (-not $legacyRel) { continue }
        $legacy = Join-Path $RepoRoot ($legacyRel -replace '/', '\')
        if (Test-Path -LiteralPath $legacy) {
            $reparseTarget = Get-ReparseTarget -Path $legacy
            if ($reparseTarget) {
                $checks.Add((Write-Check 'manifest' "$($tool.id) legacy (deferred)" 'FAIL' "deferred legacy path must be a real directory, found reparse point -> $reparseTarget"))
                $failures++
            }
            else {
                $checks.Add((Write-Check 'manifest' "$($tool.id) legacy (deferred)" 'PASS' $legacy))
            }
        }
        else {
            $checks.Add((Write-Check 'manifest' "$($tool.id) legacy (deferred)" 'FAIL' "missing $legacy"))
            $failures++
        }
        if ($tool.canonicalPath) {
            $checks.Add((Write-Check 'manifest' "$($tool.id) canonical while deferred" 'FAIL' 'canonicalPath must be null'))
            $failures++
        }
        $deferredCanonical = Join-Path $RepoRoot (".build-tool/toolchains/$($tool.id)")
        if (Test-Path -LiteralPath $deferredCanonical) {
            $checks.Add((Write-Check 'manifest' "$($tool.id) deferred canonical forbidden" 'FAIL' "unexpected $deferredCanonical"))
            $failures++
        }
        else {
            $checks.Add((Write-Check 'manifest' "$($tool.id) deferred canonical forbidden" 'PASS' 'absent'))
        }
        continue
    }
    if ($null -eq $tool.migratedAt -or $tool.migratedAt -eq '') { continue }
    $rel = if ($tool.installPath) { $tool.installPath } elseif ($tool.canonicalPath) { $tool.canonicalPath } else { $null }
    if (-not $rel) { continue }
    $canonical = Join-Path $RepoRoot ($rel -replace '/', '\')
    if (Test-Path -LiteralPath $canonical) {
        $checks.Add((Write-Check 'manifest' "$($tool.id) installPath" 'PASS' $canonical))
    }
    else {
        $checks.Add((Write-Check 'manifest' "$($tool.id) installPath" 'FAIL' "missing $canonical"))
        $failures++
    }
    $canonicalNormalized = Normalize-CheckPath $canonical
    foreach ($legacyRel in @($tool.legacyJunctionPaths)) {
        if (-not $legacyRel) { continue }
        $legacy = Join-Path $RepoRoot ($legacyRel -replace '/', '\')
        if (-not (Test-Path -LiteralPath $legacy)) {
            $checks.Add((Write-Check 'manifest' "$($tool.id) legacy junction $legacyRel" 'FAIL' "missing $legacy"))
            $failures++
            continue
        }
        $target = Get-ReparseTarget -Path $legacy
        $expectedTarget = $canonicalNormalized
        if ($tool.id -eq 'rust') {
            $leaf = Split-Path -Leaf $legacy
            $expectedTarget = Normalize-CheckPath (Join-Path $RepoRoot ".build-tool/toolchains/rust/$leaf")
        }
        if (-not $target) {
            $checks.Add((Write-Check 'manifest' "$($tool.id) legacy junction $legacyRel" 'FAIL' "not a junction/reparse point: $legacy"))
            $failures++
        }
        elseif ($target -ne $expectedTarget) {
            $checks.Add((Write-Check 'manifest' "$($tool.id) legacy junction $legacyRel" 'FAIL' "target=$target expected=$expectedTarget"))
            $failures++
        }
        else {
            $checks.Add((Write-Check 'manifest' "$($tool.id) legacy junction $legacyRel" 'PASS' $target))
        }
    }
}

# --- Components (SHA-256) ---
$compDir = $layout.ComponentsWindows.Path
if ($compDir) {
    foreach ($prop in $manifest.componentsWindows.PSObject.Properties) {
        $name = $prop.Name
        $expected = $prop.Value.ToString().ToLowerInvariant()
        $file = Join-Path $compDir $name
        if (-not (Test-Path -LiteralPath $file)) {
            $checks.Add((Write-Check 'components' "file $name" 'FAIL' "missing $file"))
            $failures++
            continue
        }
        $actual = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($actual -ne $expected) {
            $checks.Add((Write-Check 'components' "sha256 $name" 'FAIL' "expected=$expected actual=$actual"))
            $failures++
        }
        else {
            $checks.Add((Write-Check 'components' "sha256 $name" 'PASS' $actual))
        }
    }
    $mihomo = Join-Path $compDir 'mihomo.exe'
    if (Test-Path -LiteralPath $mihomo) {
        $verLine = (& $mihomo -v 2>&1 | Select-Object -First 1 | Out-String).Trim()
        $ok = $verLine -match $manifest.pin.mihomo
        $checks.Add((Write-Check 'mihomo' 'mihomo.exe -v' ($(if ($ok) { 'PASS' } else { 'FAIL' })) $verLine))
        if (-not $ok) { $failures++ }
    }
}
else {
    $checks.Add((Write-Check 'components' 'resolve ComponentsWindows' 'BLOCKED' 'directory missing'))
    $blocked++
}

# --- Go ---
$goExe = if ($layout.Go.Path) { Join-Path $layout.Go.Path 'bin/go.exe' } else { $null }
if ($goExe -and (Test-Path -LiteralPath $goExe)) {
    $out = (& $goExe version 2>&1 | Out-String).Trim()
    $ok = $out -match [regex]::Escape($manifest.pin.go)
    $checks.Add((Write-Check 'go' 'go version' ($(if ($ok) { 'PASS' } else { 'FAIL' })) $out))
    if (-not $ok) { $failures++ }
}
else {
    $checks.Add((Write-Check 'go' 'go.exe' 'BLOCKED' 'missing'))
    $blocked++
}

# --- Rust + targets ---
$rustupExe = if ($layout.CargoHome.Path) { Join-Path $layout.CargoHome.Path 'bin/rustup.exe' } else { $null }
if ($rustupExe -and (Test-Path -LiteralPath $rustupExe)) {
    $savedRu = $env:RUSTUP_HOME
    $savedCa = $env:CARGO_HOME
    try {
        $env:RUSTUP_HOME = $layout.RustupHome.Path
        $env:CARGO_HOME = $layout.CargoHome.Path
        $rustc = Join-Path $layout.CargoHome.Path 'bin/rustc.exe'
        $rv = if (Test-Path -LiteralPath $rustc) { (& $rustc -V 2>&1 | Out-String).Trim() } else { 'rustc missing' }
        $okRust = $rv -match $manifest.pin.rustc
        $checks.Add((Write-Check 'rust' 'rustc -V' ($(if ($okRust) { 'PASS' } else { 'FAIL' })) $rv))
        if (-not $okRust) { $failures++ }

        $installed = (& $rustupExe target list --installed 2>&1 | Out-String).Trim() -split "`r?`n"
        foreach ($t in $manifest.rustRequiredTargets) {
            $present = $installed -contains $t
            $targetResult = if ($present) { 'PASS' } else { 'FAIL' }
            $targetLog = if ($present) { 'installed' } else { 'missing' }
            $checks.Add((Write-Check 'rust-target' "rustup target $t" $targetResult $targetLog))
            if (-not $present) { $failures++ }
        }
        $checks.Add((Write-Check 'rust' 'authoritative' 'INFO' $layout.RustAuthoritative))
    }
    finally {
        $env:RUSTUP_HOME = $savedRu
        $env:CARGO_HOME = $savedCa
    }
}
else {
    $checks.Add((Write-Check 'rust' 'rustup.exe' 'BLOCKED' 'missing'))
    $blocked++
}

# --- Flutter ---
$flutterBat = if ($layout.FlutterRoot.Path) { Join-Path $layout.FlutterRoot.Path 'bin/flutter.bat' } else { $null }
if ($flutterBat -and (Test-Path -LiteralPath $flutterBat)) {
    $fv = (& $flutterBat --version 2>&1 | Select-Object -First 1 | Out-String).Trim()
    $ok = $fv -match $manifest.pin.flutter
    $checks.Add((Write-Check 'flutter' 'flutter --version' ($(if ($ok) { 'PASS' } else { 'FAIL' })) $fv))
    if (-not $ok) { $failures++ }
}
else {
    $checks.Add((Write-Check 'flutter' 'flutter.bat' 'BLOCKED' 'missing'))
    $blocked++
}

# --- Android SDK / NDK clang ---
$sdk = $layout.AndroidSdk.Path
if ($sdk) {
    $llvmBin = Join-Path $sdk 'ndk/30.0.16248370/toolchains/llvm/prebuilt/windows-x86_64/bin'
    $ndkProbes = @(
        'llvm-ar.exe',
        'aarch64-linux-android21-clang.cmd',
        'armv7a-linux-androideabi21-clang.cmd',
        'x86_64-linux-android21-clang.cmd'
    )
    foreach ($probe in $ndkProbes) {
        $probePath = Join-Path $llvmBin $probe
        if (Test-Path -LiteralPath $probePath) {
            $checks.Add((Write-Check 'android-ndk' $probe 'PASS' $probePath))
        }
        else {
            $checks.Add((Write-Check 'android-ndk' $probe 'FAIL' "missing $probePath"))
            $failures++
        }
    }
    $llvmAr = Join-Path $llvmBin 'llvm-ar.exe'
    if (Test-Path -LiteralPath $llvmAr) {
        $arVer = ((& $llvmAr --version 2>&1 | Select-Object -First 1) | Out-String).Trim()
        $checks.Add((Write-Check 'android-ndk' 'llvm-ar --version' 'PASS' $arVer))
    }
    $clang = Join-Path $llvmBin 'aarch64-linux-android21-clang.cmd'
    if (Test-Path -LiteralPath $clang) {
        $cv = (cmd.exe /d /s /c "`"$clang`" --version" 2>&1 | Select-Object -First 1 | Out-String).Trim()
        $checks.Add((Write-Check 'android-ndk' 'clang --version' 'PASS' $cv))
    }
    $sdkmanager = Get-ChildItem -LiteralPath $sdk -Recurse -Filter 'sdkmanager.bat' -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($sdkmanager) {
        $savedAh = $env:ANDROID_HOME
        $savedAs = $env:ANDROID_SDK_ROOT
        try {
            $env:ANDROID_HOME = $sdk
            $env:ANDROID_SDK_ROOT = $sdk
            $sm = (cmd.exe /d /s /c "`"$($sdkmanager.FullName)`" --list" 2>&1 | Select-Object -First 1 | Out-String).Trim()
            $okSm = $sm -match 'Installed packages|sdkmanager|Warning'
            $checks.Add((Write-Check 'android-sdk' 'sdkmanager --list' ($(if ($okSm) { 'PASS' } else { 'WARN' })) $sm))
        }
        finally {
            $env:ANDROID_HOME = $savedAh
            $env:ANDROID_SDK_ROOT = $savedAs
        }
    }
    else {
        $checks.Add((Write-Check 'android-sdk' 'sdkmanager.bat' 'WARN' 'not found under repo SDK'))
    }
    if ($env:LOCALAPPDATA) {
        $cSdk = Join-Path $env:LOCALAPPDATA 'Android\sdk'
        if ((Test-Path -LiteralPath $cSdk) -and ($sdk -ne $cSdk)) {
            $checks.Add((Write-Check 'android-sdk' 'flutter-doctor C: sdk (info)' 'INFO' "$cSdk (doctor may prefer this; build-android uses repo SDK above)"))
        }
    }
}
else {
    $checks.Add((Write-Check 'android-sdk' 'resolve' 'BLOCKED' 'missing'))
    $blocked++
}

# --- Inno ---
$iscc = if ($layout.InnoRoot.Path) { Join-Path $layout.InnoRoot.Path 'compiler/ISCC.exe' } else { $null }
if ($iscc -and (Test-Path -LiteralPath $iscc)) {
    $checks.Add((Write-Check 'inno' 'ISCC.exe exists' 'PASS' $iscc))
}
else {
    $checks.Add((Write-Check 'inno' 'ISCC.exe' 'BLOCKED' 'missing'))
    $blocked++
}

# --- MSVC vcvars ---
$vcvars = if ($layout.MsvcRoot.Path) { Join-Path $layout.MsvcRoot.Path 'VC/Auxiliary/Build/vcvars64.bat' } else { $null }
if ($vcvars -and (Test-Path -LiteralPath $vcvars)) {
    $checks.Add((Write-Check 'msvc' 'vcvars64.bat exists' 'PASS' $vcvars))
}
else {
    $checks.Add((Write-Check 'msvc' 'vcvars64.bat' 'BLOCKED' 'missing'))
    $blocked++
}

# --- JDK: strict FAIL without -AllowMissingJdk (Android/local release batches require vendored Zulu 25) ---
if ($layout.JdkHome.Path) {
    $java = Join-Path $layout.JdkHome.Path 'bin/java.exe'
    if (-not (Test-Path -LiteralPath $java)) {
        $java = (Get-ChildItem -LiteralPath $layout.JdkHome.Path -Filter 'java.exe' -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1).FullName
    }
    if ($java -and (Test-Path -LiteralPath $java)) {
        $jv = (& $java -version 2>&1 | Select-Object -First 1 | Out-String).Trim()
        $pin = $manifest.pin.jdkVersionString
        $jok = if ($pin) { $jv -match [regex]::Escape($pin) } else { $true }
        $checks.Add((Write-Check 'jdk' 'java -version' ($(if ($jok) { 'PASS' } else { 'FAIL' })) $jv))
        if (-not $jok) { $failures++ }
    }
    else {
        $checks.Add((Write-Check 'jdk' 'java.exe' 'FAIL' 'not found under jdk home'))
        $failures++
    }
}
else {
    if ($AllowMissingJdk) {
        $checks.Add((Write-Check 'jdk' 'JAVA_HOME tree' 'WARN' 'missing; run provision-jdk-zulu.ps1 for Android batches'))
    }
    else {
        $checks.Add((Write-Check 'jdk' 'JAVA_HOME tree' 'FAIL' 'missing .build-tool/toolchains/jdk/zulu-25'))
        $failures++
    }
}

# --- vswhere read-only (MSVC registration) ---
$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio/Installer/vswhere.exe'
if (Test-Path -LiteralPath $vswhere) {
    $json = & $vswhere -all -format json 2>$null | ConvertFrom-Json
    $repoHits = @($json | Where-Object { $_.installationPath -match 'clashforwindows|ClashNative|\\Native\\' })
    if ($repoHits.Count -gt 0) {
        foreach ($hit in $repoHits) {
            $checks.Add((Write-Check 'vswhere' 'installationPath' 'INFO' $hit.installationPath))
        }
    }
    else {
        $checks.Add((Write-Check 'vswhere' 'repo MSVC instance' 'PASS' 'no VS instance under repo paths'))
    }
}
else {
    $checks.Add((Write-Check 'vswhere' 'vswhere.exe' 'WARN' 'not installed'))
}

# --- Path length probes ---
if (-not $SkipPathLength) {
    foreach ($rel in $manifest.pathLengthProbe) {
        $relWin = $rel -replace '/', '\'
        $ndkRel = $rel -replace '^toolchains/android-sdk/', ''
        $flutterRel = $rel -replace '^toolchains/flutter/', ''
        $candidates = [System.Collections.Generic.List[string]]::new()
        if ($layout.AndroidSdk.Path) {
            $candidates.Add((Join-Path $layout.AndroidSdk.Path ($ndkRel -replace '/', '\')))
        }
        if ($layout.FlutterRoot.Path) {
            $candidates.Add((Join-Path $layout.FlutterRoot.Path ($flutterRel -replace '/', '\')))
        }
        $candidates.Add((Join-Path $layout.BuildToolRoot $relWin))
        $cand = $candidates | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
        if (-not $cand) {
            $checks.Add((Write-Check 'path-length' $rel 'SKIP' 'probe file absent'))
            continue
        }
        $len = $cand.Length
        $ok = Test-PathLength -Path $cand
        $plResult = if ($ok) { 'PASS' } else { 'FAIL' }
        $checks.Add((Write-Check 'path-length' $rel $plResult "len=$len path=$cand"))
        if (-not $ok) { $failures++ }
    }
}

Write-Host ''
Write-Host '=== verify-build-tool summary ==='
$checks | Format-Table -AutoSize
Write-Host ("FAIL={0} BLOCKED={1}" -f $failures, $blocked)

if ($failures -gt 0) { exit 2 }
if ($blocked -gt 0) { exit 3 }
exit 0