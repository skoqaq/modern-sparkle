#Requires -Version 7.0
param([ValidateSet('Windows','Linux')][string]$Platform = $(if($IsWindows){'Windows'}else{'Linux'}),
      [string]$Flutter = 'flutter',[string]$Go = 'go',[string]$Cargo = 'cargo')
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
$repoRoot = (Resolve-Path -LiteralPath (Join-Path $root '..')).Path
$sub = if($Platform -eq 'Windows'){'windows'}else{'linux'}
$suffix = if($IsWindows){'.exe'}else{''}
if(($Platform -eq 'Windows') -ne $IsWindows) { throw "Build the Flutter $Platform bundle on a $Platform host." }
if ($Platform -eq 'Windows' -and $IsWindows) {
    . (Join-Path $repoRoot '.build-tool/scripts/resolve-build-tool.lib.ps1')
    $bt = Get-CfwBuildToolLayout -Root $repoRoot
    if ($Go -eq 'go' -and $bt.Go.Path) {
        $goExe = Join-Path $bt.Go.Path "bin/go$suffix"
        if (Test-Path -LiteralPath $goExe) { $Go = $goExe }
    }
    if ($Flutter -eq 'flutter' -and $bt.FlutterRoot.Path) {
        $flutterBat = Join-Path $bt.FlutterRoot.Path "bin/flutter.bat"
        if (Test-Path -LiteralPath $flutterBat) { $Flutter = $flutterBat }
    }
    if ($Cargo -eq 'cargo' -and $bt.CargoHome.Path -and $bt.RustupHome.Path) {
        $env:RUSTUP_HOME = $bt.RustupHome.Path
        $env:CARGO_HOME = $bt.CargoHome.Path
        $cargoExe = Join-Path $bt.CargoHome.Path "bin/cargo$suffix"
        if (Test-Path -LiteralPath $cargoExe) { $Cargo = $cargoExe }
    }
}
$components = Join-Path $root ".build/components/$sub"
New-Item -ItemType Directory -Path $components -Force | Out-Null
function Invoke-Checked([string]$Tool,[string[]]$Arguments) {
    & $Tool @Arguments
    if($LASTEXITCODE){throw "$Tool failed ($LASTEXITCODE)"}
}
Push-Location "$root/bridge"
try {
    Invoke-Checked $Go @('test','./...')
    Invoke-Checked $Go @('build','-trimpath','-ldflags','-s -w','-o',"$components/cfw-bridge$suffix",'.')
} finally { Pop-Location }
Push-Location "$root/system"
try {
    $target = if ($sub -eq 'linux') { Join-Path $HOME '.cache/cargo-targets/cfw-native' }
              else { Join-Path $root ".build/rust-$sub" }
    Invoke-Checked $Cargo @('test','--locked','--target-dir',$target)
    Invoke-Checked $Cargo @('build','--locked','--release','--target-dir',$target)
    Copy-Item "$target/release/cfw-system$suffix" $components -Force
} finally { Pop-Location }
Push-Location "$root/desktop"
try {
    Invoke-Checked $Flutter @('pub','get','--enforce-lockfile')
    Invoke-Checked $Flutter @('build',$sub,'--release','--no-pub')
} finally { Pop-Location }
