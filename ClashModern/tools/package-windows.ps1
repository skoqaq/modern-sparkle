#Requires -Version 7.0
[CmdletBinding()]
param(
    [string]$UI,
    [string]$Components,
    [string]$CRT,
    [string]$ISCC,
    [string]$DumpBin,
    [string]$Rcedit,
    [string]$LoopbackHelper,
    [string]$Version = '',
    [string]$PortableZip = '',
    [switch]$SkipSign
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\..\ClashElectron\version.ps1')
$Version = Get-CfwReleaseVersion $Version
$peVersion = ConvertTo-CfwPeVersion $Version
[Console]::InputEncoding = [System.Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
$OutputEncoding = [System.Text.UTF8Encoding]::new($false)

$ClashModernRoot = Split-Path -Parent $PSScriptRoot
$RepoRoot = Split-Path -Parent $ClashModernRoot
. (Join-Path $RepoRoot '.build-tool/scripts/resolve-build-tool.lib.ps1')
$layout = Get-CfwBuildToolLayout -Root $RepoRoot

if (-not $UI) { $UI = Join-Path $ClashModernRoot 'app\build\windows\x64\runner\Release' }
if (-not $Components) {
    $Components = Join-Path $ClashModernRoot '.build\components\windows'
}
foreach ($name in 'clashmodern-service.exe', 'mihomo.exe', 'wintun.dll', 'Country.mmdb') {
    $src = Join-Path $Components $name
    if (!(Test-Path -LiteralPath $src)) { throw "Missing component: $src" }
}
if (-not $ISCC) {
    $ISCC = if ($layout.InnoRoot.Path) { Join-Path $layout.InnoRoot.Path 'compiler\ISCC.exe' } else { Join-Path $RepoRoot '.build\inno\compiler\ISCC.exe' }
}
if (-not $Rcedit) { $Rcedit = Join-Path $RepoRoot '.build\work\tools\node_modules\rcedit\bin\rcedit-x64.exe' }
if (-not $LoopbackHelper) { $LoopbackHelper = Join-Path $RepoRoot '.build\runtime-stage\resources\static\files\win\common\EnableLoopback.exe' }

if (!(Test-Path -LiteralPath $UI)) { throw "UI release directory not found: $UI" }
if (!(Test-Path -LiteralPath $ISCC)) { throw "Inno Setup ISCC.exe not found: $ISCC" }

$msvcRoot = if ($env:CFW_MSVC_ROOT -and (Test-Path -LiteralPath $env:CFW_MSVC_ROOT)) {
    $env:CFW_MSVC_ROOT
}
elseif ($layout.MsvcRoot.Path) {
    $layout.MsvcRoot.Path
}
else {
    Join-Path $RepoRoot 'ClashNative\.build\msvc'
}

if (-not $DumpBin) {
    $msvcDumpBin = Get-ChildItem (Join-Path $msvcRoot 'VC\Tools\MSVC\*\bin\Hostx64\x64\dumpbin.exe') -ErrorAction SilentlyContinue |
        Sort-Object FullName -Descending | Select-Object -First 1
    if ($msvcDumpBin) {
        $DumpBin = $msvcDumpBin.FullName
    } else {
        $vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
        if (Test-Path -LiteralPath $vswhere) {
            $vs = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
            if ($vs) {
                $DumpBin = (Get-ChildItem "$vs\VC\Tools\MSVC\*\bin\Hostx64\x64\dumpbin.exe" -ErrorAction SilentlyContinue | Sort-Object FullName -Descending | Select-Object -First 1).FullName
            }
        }
    }
}

if (-not $CRT) {
    $crtCandidate = Get-ChildItem (Join-Path $msvcRoot 'VC\Redist\MSVC\*\x64\Microsoft.VC*.CRT') -Directory -ErrorAction SilentlyContinue |
        Sort-Object FullName -Descending | Select-Object -First 1
    if (-not $crtCandidate) {
        $vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
        if (Test-Path -LiteralPath $vswhere) {
            $vs = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
            if ($vs) {
                $crtCandidate = Get-ChildItem "$vs\VC\Redist\MSVC\*\x64\Microsoft.VC*.CRT" -Directory -ErrorAction SilentlyContinue |
                    Sort-Object FullName -Descending | Select-Object -First 1
            }
        }
    }
    if ($crtCandidate) { $CRT = $crtCandidate.FullName }
}

$work = Join-Path $ClashModernRoot ('.build\package-' + [guid]::NewGuid().ToString('N'))
$bundle = Join-Path $work 'bundle'
$distDir = Join-Path $RepoRoot 'dist\ClashModern'
New-Item -ItemType Directory -Path "$bundle\native", $distDir -Force | Out-Null

try {
    Copy-Item "$UI\*" $bundle -Recurse -Force
    $staleBundleNativeCore = Join-Path $bundle 'native\clashmodern_core.dll'
    if (Test-Path -LiteralPath $staleBundleNativeCore) { Remove-Item -LiteralPath $staleBundleNativeCore -Force }
    $coreDll = Join-Path $ClashModernRoot 'target\release\clashmodern_core.dll'
    if (Test-Path -LiteralPath $coreDll) {
        Copy-Item -LiteralPath $coreDll -Destination $bundle -Force
    } elseif (!(Test-Path -LiteralPath (Join-Path $bundle 'clashmodern_core.dll'))) {
        throw "clashmodern_core.dll missing from $UI and $coreDll"
    }

    foreach ($name in 'clashmodern-service.exe', 'mihomo.exe', 'wintun.dll', 'Country.mmdb') {
        $src = Join-Path $Components $name
        if (!(Test-Path -LiteralPath $src)) { throw "Missing component: $src" }
        Copy-Item -LiteralPath $src -Destination "$bundle\native" -Force
    }

    $runtimeStage = Join-Path $RepoRoot '.build\runtime-stage'
    if (!(Test-Path -LiteralPath $runtimeStage)) { $runtimeStage = Join-Path $RepoRoot '.build\runtime' }
    if (!(Test-Path -LiteralPath $LoopbackHelper)) {
        $stageLoopback = Join-Path $runtimeStage 'resources\static\files\win\common\EnableLoopback.exe'
        if (Test-Path -LiteralPath $stageLoopback) { $LoopbackHelper = $stageLoopback }
    }
    if (!(Test-Path -LiteralPath $LoopbackHelper)) {
        $baseLoopback = Join-Path $RepoRoot '.build\base-stage\resources\static\files\win\common\EnableLoopback.exe'
        if (Test-Path -LiteralPath $baseLoopback) { $LoopbackHelper = $baseLoopback }
    }
    if (Test-Path -LiteralPath $LoopbackHelper) {
        Copy-Item -LiteralPath $LoopbackHelper -Destination "$bundle\native\EnableLoopback.exe" -Force
    } else {
        Write-Warning "EnableLoopback.exe not found; skipping optional UWP helper."
    }

    $tapSource = Join-Path $runtimeStage 'resources\static\files\win\common\tun2socks\amd64'
    if (Test-Path -LiteralPath $tapSource) {
        New-Item -ItemType Directory -Path "$bundle\native\tap" -Force | Out-Null
        Copy-Item $tapSource "$bundle\native\tap" -Recurse -Force
    }
    $tun2socks = Join-Path $runtimeStage 'resources\static\files\win\x64\go-tun2socks.exe'
    if (Test-Path -LiteralPath $tun2socks) {
        Copy-Item -LiteralPath $tun2socks -Destination "$bundle\native\go-tun2socks.exe" -Force
    }

    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'general-windows.ps1') -Destination "$bundle\native" -Force
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'service.ps1') -Destination "$bundle\native" -Force
    $mihomoLicense = Join-Path $RepoRoot 'ClashNative\tools\Mihomo-LICENSE'
    if (Test-Path -LiteralPath $mihomoLicense) {
        Copy-Item -LiteralPath $mihomoLicense -Destination "$bundle\native" -Force
    }
    foreach ($notice in @(
        (Join-Path $RepoRoot 'LICENSE'),
        (Join-Path $RepoRoot 'THIRD_PARTY_NOTICES.md'),
        (Join-Path $RepoRoot 'ClashModern\app\assets\MiSans-License.pdf')
    )) {
        if (Test-Path -LiteralPath $notice) {
            Copy-Item -LiteralPath $notice -Destination "$bundle\native" -Force
        }
    }

    # Explicitly verify subconverter is NOT bundled.
    Get-ChildItem -LiteralPath $bundle -Recurse -Filter '*subconverter*' -ErrorAction SilentlyContinue | ForEach-Object {
        Remove-Item -LiteralPath $_.FullName -Recurse -Force
    }

    if ($DumpBin -and $CRT -and (Test-Path -LiteralPath $DumpBin) -and (Test-Path -LiteralPath $CRT)) {
        $queue = [Collections.Generic.Queue[string]]::new()
        Get-ChildItem $bundle -Recurse -File | Where-Object { $_.Extension -in '.exe', '.dll' } | Sort-Object { $_.FullName.ToLowerInvariant() } | ForEach-Object { $queue.Enqueue($_.FullName) }
        while ($queue.Count) {
            $inputFile = $queue.Dequeue()
            $imports = & $DumpBin /nologo /dependents $inputFile
            if ($LASTEXITCODE) { throw "Reading imports failed for $inputFile" }
            foreach ($line in $imports) {
                $name = $line.Trim()
                if ($name -notmatch '^[\w.-]+\.dll$') { continue }
                $dep = Join-Path $CRT $name
                if ((Test-Path -LiteralPath $dep) -and !(Test-Path -LiteralPath "$bundle\$name")) {
                    Copy-Item -LiteralPath $dep "$bundle\$name"
                    $queue.Enqueue("$bundle\$name")
                }
            }
        }
    }

    $iconPath = Join-Path $ClashModernRoot 'app\windows\runner\resources\app_icon.ico'
    $policyPath = Join-Path $RepoRoot 'ClashElectron\sign-policy.ps1'
    $cert = $null
    $cloudSigning = $false
    if (Test-Path -LiteralPath $policyPath) {
        . $policyPath
        $resolved = Resolve-CfwSigningCert
        if ($resolved) { $cert = $resolved.Certificate }
        $cloudSigning = (-not $SkipSign) -and (Test-CfwSsignBackend)
    }

    $doSign = (-not $SkipSign) -and (($null -ne $cert) -or $cloudSigning)
    if ((-not $SkipSign) -and (-not $doSign)) {
        Write-Warning "No signing certificate from the shared policy is available; falling back to unsigned package."
    }

    $versionCode = Get-Date -Format 'yyyyMMdd-HHmmss'
    $gitSha = ''
    if (Get-Command git -ErrorAction SilentlyContinue) {
        $gitSha = (& git -C $RepoRoot rev-parse --short=7 HEAD 2>$null | Out-String).Trim()
        if ($LASTEXITCODE -ne 0) { $gitSha = '' }
    }
    if ($gitSha) {
        $versionCode = "$versionCode+$gitSha"
    }
    $isccArgs = @(
        "/DBundle=$bundle",
        "/DIcon=$iconPath",
        "/DVersionCode=$versionCode",
        "/DReleaseVersion=$Version",
        "/DPeVersion=$peVersion",
        "/O$work"
    )

    $coreExe = Join-Path $bundle 'native\mihomo.exe'
    $preSignedTargets = @(
        (Join-Path $bundle 'ModernSparkle.exe'),
        (Join-Path $bundle 'clashmodern_core.dll'),
        (Join-Path $bundle 'native\clashmodern-service.exe'),
        $coreExe
    )
    $bundlePreSigned = (Get-Command Test-CfwSignatureAllowed -ErrorAction SilentlyContinue) -and (
        @($preSignedTargets | Where-Object {
            (Test-Path -LiteralPath $_ -PathType Leaf) -and (Test-CfwSignatureAllowed (Get-AuthenticodeSignature -LiteralPath $_))
        }).Count -eq $preSignedTargets.Count
    )
    if ($bundlePreSigned) {
        Write-Host "Bundle already carries approved project signatures; skipping brand-core.ps1"
    } elseif (Test-Path -LiteralPath $Rcedit) {
        & (Join-Path $RepoRoot 'ClashElectron\brand-core.ps1') -Editor $Rcedit -Core $coreExe -Icon $iconPath -Product 'ClashModern Core'
        if ($LASTEXITCODE) { throw "brand-core.ps1 failed ($LASTEXITCODE)" }
    } elseif ($doSign) {
        throw "rcedit is required to brand the core executable: $Rcedit"
    }

    if ($doSign) {
        if ($bundlePreSigned) {
            Write-Host "Bundle already carries approved project signatures; skipping redundant sign-bundle.ps1"
        } else {
            & (Join-Path $RepoRoot 'ClashNative\tools\sign-bundle.ps1') -Bundle $bundle -Description 'Clash Modern'
            if ($LASTEXITCODE) { throw "sign-bundle.ps1 failed ($LASTEXITCODE)" }
        }

        if ($cloudSigning) {
            # Cloud ssign signs PE images only; no catalog signature in CI builds.
            Write-Host 'ssign backend: skipping resources.cat'
        } else {
            $catalog = Join-Path $work 'resources.cat'
            New-FileCatalog -Path $bundle -CatalogFilePath $catalog -CatalogVersion 2.0 | Out-Null
            & (Join-Path $RepoRoot 'ClashNative\tools\sign.ps1') -File $catalog -Description 'Clash Modern'
            if ($LASTEXITCODE) { throw "Catalog signing failed ($LASTEXITCODE)" }
            if ((Test-FileCatalog -Path $bundle -CatalogFilePath $catalog) -ne 'Valid') { throw 'Package catalog verification failed' }
            Move-Item -LiteralPath $catalog -Destination $bundle
        }

        $signScript = Join-Path $RepoRoot 'ClashNative\tools\sign.ps1'
        $signCommand = '/SCFW=$q{0}$q -NoLogo -NoProfile -File $q{1}$q -File $f -Description $qClash Modern$q' -f "$PSHOME\pwsh.exe", $signScript
        $isccArgs += $signCommand
    } else {
        $isccArgs += '/DSkipSign=1'
        # Loud bypass: record exactly which files the unsigned package ships so gates and
        # auditors can detect output that never went through the signing policy.
        if (Get-Command Write-CfwSigningBypass -ErrorAction SilentlyContinue) {
            Write-CfwSigningBypass -Directory $bundle -Reason 'package-windows.ps1 built without signing (-SkipSign or no policy certificate)' -Warning 'Installer/zip produced WITHOUT project signatures.'
        }
    }

    $isccArgs += (Join-Path $PSScriptRoot 'installer.iss')
    & $ISCC @isccArgs
    if ($LASTEXITCODE) { throw "Inno Setup compilation failed ($LASTEXITCODE)" }

    $file = Join-Path $work "ModernSparkle-$Version-windows-x64-setup.exe"
    if (!(Test-Path -LiteralPath $file)) { throw "Installer output missing: $file" }
    if ($doSign) {
        if ((Get-AuthenticodeSignature -LiteralPath $file).Status -ne 'Valid') { throw 'Invalid installer signature' }
    }

    $out = Join-Path $distDir (Split-Path $file -Leaf)
    [IO.File]::Move($file, $out, $true)
    $sha = (Get-FileHash -LiteralPath $out -Algorithm SHA256).Hash.ToLowerInvariant()
    $sha512 = (Get-FileHash -LiteralPath $out -Algorithm SHA512).Hash.ToLowerInvariant()
    Set-Content -LiteralPath "$out.sha256" -Value "$sha  $(Split-Path $out -Leaf)" -Encoding utf8NoBOM
    Set-Content -LiteralPath "$out.sha512" -Value "$sha512  $(Split-Path $out -Leaf)" -Encoding utf8NoBOM
    Get-Item -LiteralPath $out | Select-Object FullName, Length

    if ($PortableZip) {
        $zipFull = [IO.Path]::GetFullPath($PortableZip)
        $zipDir = Split-Path -Parent $zipFull
        if ($zipDir) { New-Item -ItemType Directory -Force -Path $zipDir | Out-Null }
        if (Test-Path -LiteralPath $zipFull) { Remove-Item -LiteralPath $zipFull -Force }
        $portableRoot = Join-Path $work "ModernSparkle-$Version-windows-x64"
        New-Item -ItemType Directory -Force -Path $portableRoot | Out-Null
        Copy-Item -Path "$bundle\*" -Destination $portableRoot -Recurse -Force
        Compress-Archive -Path $portableRoot -DestinationPath $zipFull -Force
        $zipSha = (Get-FileHash -LiteralPath $zipFull -Algorithm SHA256).Hash.ToLowerInvariant()
        $zipSha512 = (Get-FileHash -LiteralPath $zipFull -Algorithm SHA512).Hash.ToLowerInvariant()
        Set-Content -LiteralPath "$zipFull.sha256" -Value "$zipSha  $(Split-Path $zipFull -Leaf)" -Encoding ascii
        Set-Content -LiteralPath "$zipFull.sha512" -Value "$zipSha512  $(Split-Path $zipFull -Leaf)" -Encoding ascii
        Get-Item -LiteralPath $zipFull | Select-Object FullName, Length
    }
} finally {
    if (Test-Path -LiteralPath $work) {
        Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
    }
}
