#Requires -Version 7.0
param([string]$MsvcVarsPath = '')

$RepoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
. (Join-Path $RepoRoot '.build-tool/scripts/resolve-build-tool.lib.ps1')
$layout = Get-CfwBuildToolLayout -Root $RepoRoot
$msvcRoot = if ($layout.MsvcRoot.Path) { $layout.MsvcRoot.Path } else { Join-Path $RepoRoot 'ClashNative/.build/msvc' }
$MsvcVarsVendored = Join-Path $msvcRoot 'VC/Auxiliary/Build/vcvars64.bat'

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

if (!(Test-Path -LiteralPath $MsvcVars -PathType Leaf)) {
    throw "MSVC vcvars64.bat not found at $MsvcVars"
}

Write-Host 'Importing MSVC x64 environment...'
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
