#Requires -Version 7.0
param(
    [Parameter(Mandatory)][string]$UI,
    [string]$Components = '',
    [Parameter(Mandatory)][string]$CRT,
    [string]$ISCC = '',
    [string]$DumpBin,
    [switch]$SkipSign,
    [string]$Rcedit = (Join-Path $PSScriptRoot '..\..\.build\work\tools\node_modules\rcedit\bin\rcedit-x64.exe'),
    [string]$LoopbackHelper = (Join-Path $PSScriptRoot '../../.build/base/resources/static/files/win/common/EnableLoopback.exe'),
    [string]$Version = ''
)
$ErrorActionPreference = 'Stop'
$repoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '../..')).Path
if (-not $Components) {
    $Components = Join-Path $repoRoot 'ClashNative\.build\native-components\windows'
}
. (Join-Path $repoRoot '.build-tool/scripts/resolve-build-tool.lib.ps1')
$layout = Get-CfwBuildToolLayout -Root $repoRoot
if (-not $ISCC) {
    $ISCC = if ($layout.InnoRoot.Path) { Join-Path $layout.InnoRoot.Path 'compiler\ISCC.exe' } else { Join-Path $repoRoot '.build\inno\compiler\ISCC.exe' }
}
if (-not (Test-Path -LiteralPath $ISCC)) { throw "Inno Setup ISCC.exe not found: $ISCC" }
. (Join-Path $PSScriptRoot '..\..\ClashElectron\version.ps1')
$Version = Get-CfwReleaseVersion $Version
$peVersion = ConvertTo-CfwPeVersion $Version
$root = Split-Path $PSScriptRoot
foreach($name in 'cfw-system.exe','cfw-bridge.exe','mihomo.exe','wintun.dll','Country.mmdb'){
    $src = Join-Path $Components $name
    if (!(Test-Path -LiteralPath $src)) { throw "Missing component: $src" }
}
if (!$DumpBin) {
    $vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
    $vs = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
    $DumpBin = (Get-ChildItem "$vs\VC\Tools\MSVC\*\bin\Hostx64\x64\dumpbin.exe" | Sort-Object FullName -Descending | Select-Object -First 1).FullName
}
$work = Join-Path "$root\.build" ('package-'+[guid]::NewGuid().ToString('N'))
$bundle = Join-Path $work 'bundle'
New-Item -ItemType Directory -Path "$bundle\native" -Force | Out-Null
Copy-Item "$UI\*" $bundle -Recurse -Force
# Sentry creates per-run state next to the executable during local testing.
$sentryState = Join-Path $bundle '.sentry-native'
if (Test-Path -LiteralPath $sentryState) {
    Remove-Item -LiteralPath $sentryState -Recurse -Force
}
foreach($name in 'cfw-system.exe','cfw-bridge.exe','mihomo.exe','wintun.dll','Country.mmdb'){
    Copy-Item -LiteralPath (Join-Path $Components $name) "$bundle\native"
}
$runtimeStage = Join-Path $PSScriptRoot '../../.build/runtime-stage'
if (!(Test-Path -LiteralPath $runtimeStage)) { $runtimeStage = Join-Path $PSScriptRoot '../../.build/runtime' }
if (!(Test-Path -LiteralPath $LoopbackHelper)) {
    $stageLoopback = Join-Path $runtimeStage 'resources/static/files/win/common/EnableLoopback.exe'
    if (Test-Path -LiteralPath $stageLoopback) { $LoopbackHelper = $stageLoopback }
}
Copy-Item -LiteralPath $LoopbackHelper -Destination "$bundle\native\EnableLoopback.exe"
$tapSource = Join-Path $runtimeStage 'resources/static/files/win/common/tun2socks'
New-Item -ItemType Directory -Path "$bundle\native\tap" | Out-Null
Copy-Item "$tapSource\amd64" "$bundle\native\tap" -Recurse
Copy-Item "$PSScriptRoot\..\..\ClashElectron\general-windows.ps1" "$bundle\native"
Copy-Item (Join-Path $runtimeStage 'resources/static/files/win/x64/go-tun2socks.exe') "$bundle\native"
Copy-Item "$PSScriptRoot\service.ps1","$PSScriptRoot\Mihomo-LICENSE" "$bundle\native"
foreach ($notice in @(
    (Join-Path $PSScriptRoot '..\..\LICENSE'),
    (Join-Path $PSScriptRoot '..\..\THIRD_PARTY_NOTICES.md'),
    (Join-Path $PSScriptRoot '..\desktop\assets\MiSans-License.pdf')
)) {
    if (Test-Path -LiteralPath $notice) {
        Copy-Item -LiteralPath $notice -Destination "$bundle\native" -Force
    }
}
$queue = [Collections.Generic.Queue[string]]::new()
Get-ChildItem $bundle -Recurse -File | Where-Object Extension -in '.exe','.dll' | Sort-Object { $_.FullName.ToLowerInvariant() } | ForEach-Object { $queue.Enqueue($_.FullName) }
while($queue.Count){
    $inputFile = $queue.Dequeue()
    $imports = & $DumpBin /nologo /dependents $inputFile
    if($LASTEXITCODE){throw "Reading imports failed for $inputFile"}
    foreach($line in $imports) {
        $name = $line.Trim()
        if($name -notmatch '^[\w.-]+\.dll$'){continue}
        $dep = Join-Path $CRT $name
        if((Test-Path -LiteralPath $dep) -and !(Test-Path -LiteralPath "$bundle\$name")){
            Copy-Item -LiteralPath $dep "$bundle\$name"
            $queue.Enqueue("$bundle\$name")
        }
    }
}
if ($SkipSign) {
    # Unsigned build: no branding drop/resign, no bundle signing, no catalog check.
} else {
    if (!(Test-Path -LiteralPath $Rcedit)) { throw "rcedit is required to brand the core executable: $Rcedit" }
    & "$PSScriptRoot/../../ClashElectron/brand-core.ps1" -Editor $Rcedit -Core (Join-Path $bundle 'native\mihomo.exe') -Icon (Join-Path $root 'desktop\assets\cfw.ico') -Product 'CFW Native Core'
    & "$PSScriptRoot/sign-bundle.ps1" -Bundle $bundle -Description 'Clash Native'
    . (Join-Path (Split-Path $root) 'ClashElectron\sign-policy.ps1')
    if (Test-CfwSsignBackend) {
        # Cloud ssign signs PE images only; no catalog signature in CI builds.
        Write-Host 'ssign backend: skipping resources.cat'
    } else {
        $catalog = Join-Path $work 'resources.cat'
        New-FileCatalog -Path $bundle -CatalogFilePath $catalog -CatalogVersion 2.0 | Out-Null
        & "$PSScriptRoot/sign.ps1" -File $catalog -Description 'Clash Native'
        if((Test-FileCatalog -Path $bundle -CatalogFilePath $catalog) -ne 'Valid'){throw 'Package catalog verification failed'}
        Move-Item -LiteralPath $catalog -Destination $bundle
    }
}
$versionCode = Get-Date -Format 'yyyyMMdd-HHmmss'
$isccArgs = @(
    "/DBundle=$bundle",
    "/DIcon=$root\desktop\assets\cfw.ico",
    "/DVersionCode=$versionCode",
    "/DReleaseVersion=$Version",
    "/DPeVersion=$peVersion",
    "/O$work"
)
if ($SkipSign) {
    $isccArgs += '/DSkipSign=1'
} else {
    $isccArgs += '/SCFW=$q{0}$q -NoLogo -NoProfile -File $q{1}$q -File $f -Description $qClash Native$q' -f "$PSHOME\pwsh.exe","$PSScriptRoot\sign.ps1"
}
& $ISCC @isccArgs "$PSScriptRoot\installer.iss"
if($LASTEXITCODE){throw 'Inno Setup compilation failed'}
$file=Join-Path $work "ModernSparkle-Native-$Version-windows-x64-setup.exe"
if(!$SkipSign -and (Get-AuthenticodeSignature -LiteralPath $file).Status -ne 'Valid'){throw 'Invalid installer signature'}
$repoRoot=Split-Path -Parent $root
$destDir=Join-Path $repoRoot 'dist\ClashNative'
New-Item -ItemType Directory -Force -Path $destDir | Out-Null
$dest=Join-Path $destDir (Split-Path $file -Leaf)
[IO.File]::Move($file,$dest,$true)
$sha=(Get-FileHash -LiteralPath $dest -Algorithm SHA256).Hash.ToLowerInvariant()
$sha512=(Get-FileHash -LiteralPath $dest -Algorithm SHA512).Hash.ToLowerInvariant()
Set-Content -LiteralPath "$dest.sha256" -Value "$sha  $(Split-Path $dest -Leaf)" -Encoding utf8NoBOM
Set-Content -LiteralPath "$dest.sha512" -Value "$sha512  $(Split-Path $dest -Leaf)" -Encoding utf8NoBOM
Get-Item -LiteralPath $dest | Select-Object FullName,Length
