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
$catalogWork = $null
try {
    if (!$SkipSign -and !$cloudSigning) {
        $catalogWork = Join-Path ([IO.Path]::GetTempPath()) ('cfw-electron-cat-' + [guid]::NewGuid().ToString('N'))
        $catalogStage = Join-Path $catalogWork 'stage'
        New-Item -ItemType Directory -Path $catalogStage -Force | Out-Null
        $runtimeRoot = $definitions.Runtime
        $runtimeFiles = @(Get-ChildItem -LiteralPath $runtimeRoot -Recurse -File)
        foreach ($rf in $runtimeFiles) {
            $rel = $rf.FullName.Substring($runtimeRoot.Length).TrimStart('\', '/')
            if (
                $rel -eq 'Clash for Windows.exe' -or
                $rel -eq 'resources.cat' -or
                $rel -eq 'resources\app.asar' -or
                $rel -eq 'resources\maintenance\maintenance.ps1' -or
                $rel -eq 'resources\maintenance\general-windows.ps1' -or
                $rel -eq 'resources\static\files\win\common\tun2socks\tap-windows-installer.exe' -or
                $rel -like 'data\*' -or
                $rel -like 'resources\subconverter\*' -or
                $rel -like 'resources\static\files\win\common\tun2socks\i386\*' -or
                $rel -like 'resources\static\files\win\common\tun2socks\*.bat'
            ) {
                continue
            }
            $dst = Join-Path $catalogStage $rel
            $dstParent = Split-Path -Parent $dst
            if (-not (Test-Path -LiteralPath $dstParent)) {
                New-Item -ItemType Directory -Path $dstParent -Force | Out-Null
            }
            Copy-Item -LiteralPath $rf.FullName -Destination $dst -Force
        }
        Copy-Item -LiteralPath $definitions.Branded -Destination (Join-Path $catalogStage "ModernSparkle-$Edition.exe") -Force
        $resDir = Join-Path $catalogStage 'resources'
        $maintDir = Join-Path $catalogStage 'resources\maintenance'
        New-Item -ItemType Directory -Path $resDir, $maintDir -Force | Out-Null
        Copy-Item -LiteralPath $definitions.Archive -Destination (Join-Path $resDir 'app.asar') -Force
        Copy-Item -LiteralPath $definitions.Maintenance -Destination (Join-Path $maintDir 'maintenance.ps1') -Force
        Copy-Item -LiteralPath $generalScript -Destination (Join-Path $maintDir 'general-windows.ps1') -Force

        $catalogFile = Join-Path $catalogWork 'resources.cat'
        New-FileCatalog -Path $catalogStage -CatalogFilePath $catalogFile -CatalogVersion 2.0 | Out-Null
        & "$PSScriptRoot/sign.ps1" -File $catalogFile -Description $signDescription
        if ((Test-FileCatalog -Path $catalogStage -CatalogFilePath $catalogFile) -ne 'Valid') {
            throw "Package catalog verification failed for $Edition"
        }
        $definitions.CatalogFile = $catalogFile
    }
    $flags = foreach ($entry in $definitions.GetEnumerator()) { '--define=' + $entry.Key + '=' + $entry.Value }
    if ($SkipSign) {
        $sign = '--define=SkipSign=1'
    } else {
        $sign = '--signtool=CFWSigner=$q' + (Join-Path $PSHOME 'pwsh.exe') + '$q -NoProfile -File $q' + (Join-Path $PSScriptRoot 'sign.ps1') + '$q -File $f -Description $q' + $signDescription + '$q'
    }
    & $compiler --quiet @flags $sign (Join-Path $PSScriptRoot 'installer.iss')
    if ($LASTEXITCODE) { throw "ISCC exited with $LASTEXITCODE" }
} finally {
    if ($catalogWork -and (Test-Path -LiteralPath $catalogWork)) {
        Remove-Item -LiteralPath $catalogWork -Recurse -Force -ErrorAction SilentlyContinue
    }
}
