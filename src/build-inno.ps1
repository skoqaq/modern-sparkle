#Requires -Version 7.0
param(
    [Parameter(Mandatory)][ValidateSet('Classic','MIUIX')][string]$Edition,
    [Parameter(Mandatory)][string]$Runtime,
    [Parameter(Mandatory)][string]$Branded,
    [Parameter(Mandatory)][string]$Archive,
    [Parameter(Mandatory)][string]$Maintenance,
    [Parameter(Mandatory)][string]$OutputPath,
    [string]$Version = '2026.12',
    [string]$VersionCode = (Get-Date -Format 'yyyyMMdd-HHmmss'),
    [switch]$SkipSign
)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
$compiler = @(
    (Join-Path $root '.build\inno\compiler\ISCC.exe')
    (Join-Path $env:ProgramFiles 'Inno Setup 7\ISCC.exe')
    (Join-Path ${env:ProgramFiles(x86)} 'Inno Setup 7\ISCC.exe')
) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (!$compiler) { $compiler = (Get-Command ISCC.exe -ErrorAction Stop).Source }
if (!$SkipSign) {
    foreach ($file in $Branded,$Maintenance) {
        if ((Get-AuthenticodeSignature -LiteralPath $file).Status -ne 'Valid') { throw "Invalid input signature on $file" }
    }
}
$OutputPath=$ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputPath)
[void][IO.Directory]::CreateDirectory($OutputPath)
$definitions = [ordered]@{
    Edition = $Edition
    ReleaseVersion = $Version
    VersionCode = $VersionCode
    Runtime = (Resolve-Path -LiteralPath $Runtime).Path
    Branded = (Resolve-Path -LiteralPath $Branded).Path
    Archive = (Resolve-Path -LiteralPath $Archive).Path
    Maintenance = (Resolve-Path -LiteralPath $Maintenance).Path
    OutputPath = (Resolve-Path -LiteralPath $OutputPath).Path
}
$generalScript=Join-Path $OutputPath "general-$Edition.ps1"
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'general-windows.ps1') -Destination $generalScript -Force
if (!$SkipSign) { & "$PSScriptRoot/sign.ps1" -File $generalScript }
$definitions.GeneralScript=$generalScript
$flags = foreach ($entry in $definitions.GetEnumerator()) { '--define=' + $entry.Key + '=' + $entry.Value }
if ($SkipSign) {
    $sign = '--define=SkipSign=1'
} else {
    $sign = '--signtool=CFWSigner=$q' + (Join-Path $PSHOME 'pwsh.exe') + '$q -NoProfile -File $q' + (Join-Path $PSScriptRoot 'sign.ps1') + '$q -File $f'
}
& $compiler --quiet @flags $sign (Join-Path $PSScriptRoot 'installer.iss')
if ($LASTEXITCODE) { throw "ISCC exited with $LASTEXITCODE" }
