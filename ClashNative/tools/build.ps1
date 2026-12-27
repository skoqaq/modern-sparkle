#Requires -Version 7.0
param([ValidateSet('Windows','Linux')][string]$Platform = $(if($IsWindows){'Windows'}else{'Linux'}),
      [string]$Flutter = 'flutter',[string]$Go = 'go',[string]$Cargo = 'cargo')
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
$sub = if($Platform -eq 'Windows'){'windows'}else{'linux'}
$suffix = if($IsWindows){'.exe'}else{''}
if(($Platform -eq 'Windows') -ne $IsWindows) { throw "Build the Flutter $Platform bundle on a $Platform host." }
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
