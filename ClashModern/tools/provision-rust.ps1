#Requires -Version 7.0
[CmdletBinding()]
param()

$ErrorActionPreference = "Stop"
[Console]::InputEncoding = [System.Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
$OutputEncoding = [System.Text.UTF8Encoding]::new($false)

$ClashModernRoot = Split-Path -Parent $PSScriptRoot
$RepoRoot = Split-Path -Parent $ClashModernRoot
. (Join-Path $RepoRoot '.build-tool/scripts/resolve-build-tool.lib.ps1')
$layout = Get-CfwBuildToolLayout -Root $RepoRoot
$canonicalRustup = Join-Path $RepoRoot '.build-tool/toolchains/rust/rustup'
$canonicalCargo = Join-Path $RepoRoot '.build-tool/toolchains/rust/cargo'
$SrcRustup = if (Test-Path -LiteralPath $canonicalRustup) { $canonicalRustup } elseif ($layout.RustupHome.Path) { $layout.RustupHome.Path } else { Join-Path $RepoRoot 'ClashNative\.build\windows-sdk\rustup' }
$SrcCargo = if (Test-Path -LiteralPath $canonicalCargo) { $canonicalCargo } elseif ($layout.CargoHome.Path) { $layout.CargoHome.Path } else { Join-Path $RepoRoot 'ClashNative\.build\windows-sdk\cargo' }

$BuildDir = Join-Path $ClashModernRoot ".build"
$DstRustup = if ($layout.RustupHome.Path) { $layout.RustupHome.Path } else { Join-Path $BuildDir "rustup" }
$DstCargo = if ($layout.CargoHome.Path) { $layout.CargoHome.Path } else { Join-Path $BuildDir "cargo" }

if (-not (Test-Path $SrcRustup)) {
    throw "Source rustup not found at $SrcRustup"
}
if (-not (Test-Path $SrcCargo)) {
    throw "Source cargo not found at $SrcCargo"
}

New-Item -ItemType Directory -Force -Path $BuildDir | Out-Null

function Copy-TreeIfMissing {
    param(
        [string]$Source,
        [string]$Destination,
        [string]$MarkerRelativePath
    )
    $normSource = [IO.Path]::GetFullPath($Source).TrimEnd('\', '/')
    $normDest = [IO.Path]::GetFullPath($Destination).TrimEnd('\', '/')
    if ($normSource -eq $normDest) {
        Write-Host "[provision-rust] Source and destination are the same: $normSource; skipping copy"
        return
    }
    $marker = Join-Path $Destination $MarkerRelativePath
    $doneSentinel = Join-Path $Destination ".copied.ok"
    if ((Test-Path $marker) -and (Test-Path $doneSentinel)) {
        Write-Host "[provision-rust] Reusing existing $Destination"
        return
    }
    Write-Host "[provision-rust] Copying $Source -> $Destination (read-only copy from ClashNative/.build)"
    New-Item -ItemType Directory -Force -Path $Destination | Out-Null
    & robocopy $Source $Destination /E /MT:16 /COPY:DAT /R:2 /W:1 /NFL /NDL /NJH /NJS /NC /NS | Out-Null
    if ($LASTEXITCODE -ge 8) {
        throw "robocopy failed with exit code $LASTEXITCODE copying $Source to $Destination"
    }
    Set-Content -Path $doneSentinel -Value "ok" -NoNewline
}

Copy-TreeIfMissing -Source $SrcRustup -Destination $DstRustup -MarkerRelativePath "settings.toml"
Copy-TreeIfMissing -Source $SrcCargo -Destination $DstCargo -MarkerRelativePath "bin\rustup.exe"

$env:RUSTUP_HOME = $DstRustup
$env:CARGO_HOME = $DstCargo
$env:PATH = "$(Join-Path $DstCargo 'bin');$env:PATH"

Write-Host "[provision-rust] RUSTUP_HOME=$env:RUSTUP_HOME"
Write-Host "[provision-rust] CARGO_HOME=$env:CARGO_HOME"
& rustup --version
& rustc --version
& cargo --version

$requiredTargets = @(
    "x86_64-pc-windows-msvc",
    "aarch64-linux-android",
    "armv7-linux-androideabi",
    "x86_64-linux-android"
)

Write-Host "[provision-rust] Adding Android targets..."
& rustup target add aarch64-linux-android armv7-linux-androideabi x86_64-linux-android
if ($LASTEXITCODE -ne 0) {
    throw "rustup target add failed with exit code $LASTEXITCODE"
}

$installed = & rustup target list --installed
if ($LASTEXITCODE -ne 0) {
    throw "rustup target list --installed failed with exit code $LASTEXITCODE"
}

Write-Host "[provision-rust] Installed targets:"
$installed | ForEach-Object { Write-Host "  - $_" }

foreach ($t in $requiredTargets) {
    if ($installed -notcontains $t) {
        throw "Missing required Rust target: $t"
    }
}

Write-Host "[provision-rust] Verified all 4 required Rust targets are installed."
