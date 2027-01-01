#Requires -Version 7.0
param(
    [Parameter(Mandatory)][ValidateSet('Classic','MIUIX')][string]$Edition,
    [ValidateSet('x64','arm64')][string]$Arch = 'x64',
    [Parameter(Mandatory)][string]$Runtime,
    [Parameter(Mandatory)][string]$Branded,
    [Parameter(Mandatory)][string]$Archive,
    [Parameter(Mandatory)][string]$Maintenance,
    [Parameter(Mandatory)][string]$OutputPath,
    [string]$Version = '',
    [string]$VersionCode = (Get-Date -Format 'yyyyMMdd-HHmmss'),
    [switch]$SkipSign
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'version.ps1')
$Version = Get-CfwReleaseVersion $Version
$peVersion = ConvertTo-CfwPeVersion $Version
$root = Split-Path $PSScriptRoot
. (Join-Path $root '.build-tool/scripts/resolve-build-tool.lib.ps1')
$layout = Get-CfwBuildToolLayout -Root $root
$innoIscc = if ($layout.InnoRoot.Path) { Join-Path $layout.InnoRoot.Path 'compiler/ISCC.exe' } else { Join-Path $root '.build\inno\compiler\ISCC.exe' }
$compiler = @(
    $innoIscc
    (Join-Path $env:ProgramFiles 'Inno Setup 7\ISCC.exe')
    (Join-Path ${env:ProgramFiles(x86)} 'Inno Setup 7\ISCC.exe')
) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (!$compiler) { $compiler = (Get-Command ISCC.exe -ErrorAction Stop).Source }
. (Join-Path $PSScriptRoot 'sign-policy.ps1')
$cloudSigning = $false
if (!$SkipSign) { $cloudSigning = Test-CfwSsignBackend }
if (!$SkipSign) {
    $signedInputs = if ($cloudSigning) { @($Branded) } else { @($Branded,$Maintenance) }
    foreach ($file in $signedInputs) {
        if ((Get-AuthenticodeSignature -LiteralPath $file).Status -ne 'Valid') { throw "Invalid input signature on $file" }
    }
}
$OutputPath=$ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputPath)
[void][IO.Directory]::CreateDirectory($OutputPath)
$definitions = [ordered]@{
    Edition = $Edition
    Arch = $Arch
    ReleaseVersion = $Version
    PeVersion = $peVersion
    VersionCode = $VersionCode
    Runtime = (Resolve-Path -LiteralPath $Runtime).Path
    Branded = (Resolve-Path -LiteralPath $Branded).Path
    Archive = (Resolve-Path -LiteralPath $Archive).Path
    Maintenance = (Resolve-Path -LiteralPath $Maintenance).Path
    OutputPath = (Resolve-Path -LiteralPath $OutputPath).Path
}
$generalScript=Join-Path $OutputPath "general-$Edition.ps1"
$generalSource=Join-Path $PSScriptRoot 'general-windows.ps1'
$reuseGeneral = $false
if (!$SkipSign -and !$cloudSigning -and (Test-Path -LiteralPath $generalScript)) {
    $existingSig = Get-AuthenticodeSignature -LiteralPath $generalScript
    if (Test-CfwSignatureAllowed $existingSig) {
        $existingText = [IO.File]::ReadAllText($generalScript, [Text.UTF8Encoding]::new($false))
        $stripped = [regex]::Replace($existingText, '\r?\n# SIG # Begin signature block[\s\S]*$', '')
        $sourceText = [IO.File]::ReadAllText($generalSource, [Text.UTF8Encoding]::new($false)).TrimEnd("`r", "`n")
        if ($stripped.TrimEnd("`r", "`n") -eq $sourceText) {
            $reuseGeneral = $true
            Write-Host "Reusing already-signed $generalScript (body unchanged)."
        }
    }
}
$signDescription = "Clash Electron $Edition"
if (!$reuseGeneral) {
    Copy-Item -LiteralPath $generalSource -Destination $generalScript -Force
    if (!$SkipSign -and !$cloudSigning) { & "$PSScriptRoot/sign.ps1" -File $generalScript -Description $signDescription }
}
$definitions.GeneralScript=$generalScript
$flags = foreach ($entry in $definitions.GetEnumerator()) { '--define=' + $entry.Key + '=' + $entry.Value }
if ($SkipSign) {
    $sign = '--define=SkipSign=1'
} else {
    $sign = '--signtool=CFWSigner=$q' + (Join-Path $PSHOME 'pwsh.exe') + '$q -NoProfile -File $q' + (Join-Path $PSScriptRoot 'sign.ps1') + '$q -File $f -Description $q' + $signDescription + '$q'
}
& $compiler --quiet @flags $sign (Join-Path $PSScriptRoot 'installer.iss')
if ($LASTEXITCODE) { throw "ISCC exited with $LASTEXITCODE" }
