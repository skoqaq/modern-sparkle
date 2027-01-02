#Requires -Version 7.0
param(
    [string]$Version = ''
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'version.ps1')
$Version = Get-CfwReleaseVersion $Version
$utf8NoBom = [Text.UTF8Encoding]::new($false)
$root = Split-Path $PSScriptRoot
$scShared = Join-Path $root 'subconverter'
$scWinExe = Join-Path $root '.build\subconverter\extract-win\subconverter\subconverter.exe'
$scLinBin = Join-Path $root '.build\subconverter\extract-lin\subconverter\subconverter'
$distDir = Join-Path $root 'dist\Subconverter'
$signScript = Join-Path $PSScriptRoot 'sign.ps1'
$fetchScript = Join-Path $PSScriptRoot 'fetch-subconverter.ps1'

if (Test-Path -LiteralPath $fetchScript) {
    & $fetchScript
    if ($LASTEXITCODE) { throw "fetch-subconverter.ps1 failed ($LASTEXITCODE)" }
}

foreach ($p in $scShared, $scWinExe, $scLinBin, $signScript) {
    if (!(Test-Path -LiteralPath $p)) { throw "Required subconverter build input missing: $p" }
}
. (Join-Path $PSScriptRoot 'sign-policy.ps1')
# Third-party prebuilt binaries are hash-pinned and never signed by the project certificate.
Assert-CfwBinaryPolicy -Path $scWinExe | Out-Null
Assert-CfwBinaryPolicy -Path $scLinBin | Out-Null
New-Item -ItemType Directory -Path $distDir -Force | Out-Null

$stageRoot = Join-Path $root '.build\subconverter\pkg-stage'
Remove-Item -Recurse -Force $stageRoot -ErrorAction SilentlyContinue

function Get-CfwSubconverterPrefWithToken([string]$PrefPath) {
    $prefText = Get-Content -LiteralPath $PrefPath -Raw -Encoding UTF8
    $tokenPattern = '(?m)^api_access_token[ \t]*=[ \t]*"[^"\r\n]*"'
    if ($prefText -notmatch $tokenPattern) { throw "pref.toml missing api_access_token: $PrefPath" }
    $token = [Guid]::NewGuid().ToString('N')
    return [regex]::Replace($prefText, $tokenPattern, "api_access_token = `"$token`"")
}

# --- 1. Windows x64 zip ---
$winStage = Join-Path $stageRoot 'windows\CFW-Subconverter'
New-Item -ItemType Directory -Path $winStage -Force | Out-Null
Copy-Item -Path "$scShared\*" -Destination $winStage -Recurse -Force
$winPref = Join-Path $winStage 'pref.toml'
[IO.File]::WriteAllText($winPref, (Get-CfwSubconverterPrefWithToken $winPref), $utf8NoBom)
Copy-Item -LiteralPath $scWinExe -Destination (Join-Path $winStage 'subconverter.exe') -Force

$winPs1 = @'
param([switch]$NoBrowser)
$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$exe = Join-Path $here 'subconverter.exe'
$prefPath = Join-Path $here 'pref.toml'
if (!(Test-Path -LiteralPath $exe)) { throw "Missing $exe" }
$port = 25500
if (Test-Path -LiteralPath $prefPath) {
    $raw = Get-Content -LiteralPath $prefPath -Raw -Encoding UTF8
    if ($raw -match '(?m)^port\s*=\s*(\d+)') { $port = [int]$Matches[1] }
}
$url = "http://127.0.0.1:$port/"
Write-Host "Starting CFW Subconverter at $url (Press Ctrl+C to stop)..."
$proc = Start-Process -FilePath $exe -WorkingDirectory $here -NoNewWindow -PassThru
try {
    $ready = $false
    for ($i = 0; $i -lt 30; $i++) {
        if ($proc.HasExited) { throw "subconverter exited early ($($proc.ExitCode))" }
        Start-Sleep -Milliseconds 150
        try {
            $resp = Invoke-WebRequest -UseBasicParsing -Uri "${url}version" -TimeoutSec 2
            if ($resp.StatusCode -eq 200) { $ready = $true; break }
        } catch {}
    }
    if (-not $ready) { throw "subconverter did not respond on $url" }
    if (-not $NoBrowser) { Start-Process $url | Out-Null }
    $proc.WaitForExit()
} finally {
    if ($proc -and -not $proc.HasExited) {
        Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
    }
}
'@
$winPs1Path = Join-Path $winStage 'start-subconverter.ps1'
[IO.File]::WriteAllText($winPs1Path, $winPs1.Replace("`r`n", "`n").Replace("`n", "`r`n"), $utf8NoBom)

$winCmd = "@echo off`r`npowershell.exe -NoProfile -ExecutionPolicy Bypass -File `"%~dp0start-subconverter.ps1`" %*`r`n"
[IO.File]::WriteAllText((Join-Path $winStage 'start-subconverter.cmd'), $winCmd, $utf8NoBom)

$resolved = Resolve-CfwSigningCert
if (-not $resolved) { throw 'No signing certificate from ClashElectron/sign-policy.ps1 is available.' }
$sigPs1 = Set-AuthenticodeSignature -LiteralPath $winPs1Path -Certificate $resolved.Certificate -HashAlgorithm SHA256 -TimestampServer $CfwSignTimestampUrls[0]
if ($sigPs1.Status -ne 'Valid' -or -not (Test-CfwSignatureAllowed $sigPs1)) { throw "Failed to sign $winPs1Path ($($sigPs1.Status))" }

$check = Get-AuthenticodeSignature -LiteralPath $winPs1Path
if ($check.Status -ne 'Valid' -or -not $check.TimeStamperCertificate) {
    throw "Invalid signature on $winPs1Path"
}
$checkSub = Get-AuthenticodeSignature -LiteralPath (Join-Path $winStage 'subconverter.exe')
if ([string]$checkSub.Status -ne 'NotSigned') {
    throw "Third-party subconverter.exe must keep its upstream signature state (expected NotSigned): $($checkSub.Status)"
}

$winZip = Join-Path $distDir "CFW.Subconverter.$Version.windows-x64.zip"
Remove-Item -LiteralPath $winZip -Force -ErrorAction SilentlyContinue
Add-Type -AssemblyName System.IO.Compression.FileSystem
[IO.Compression.ZipFile]::CreateFromDirectory((Join-Path $stageRoot 'windows'), $winZip, [IO.Compression.CompressionLevel]::Optimal, $false)
$winSha = (Get-FileHash -LiteralPath $winZip -Algorithm SHA256).Hash.ToLowerInvariant()
$winSha512 = (Get-FileHash -LiteralPath $winZip -Algorithm SHA512).Hash.ToLowerInvariant()
Set-Content -LiteralPath "$winZip.sha256" -Value "$winSha  $(Split-Path $winZip -Leaf)" -Encoding ascii
Set-Content -LiteralPath "$winZip.sha512" -Value "$winSha512  $(Split-Path $winZip -Leaf)" -Encoding ascii

# --- 2. Linux amd64 tar.gz + .sha256 + .sha512 ---
$linStage = Join-Path $stageRoot 'linux\cfw-subconverter'
New-Item -ItemType Directory -Path $linStage -Force | Out-Null
Copy-Item -Path "$scShared\*" -Destination $linStage -Recurse -Force
$linPref = Join-Path $linStage 'pref.toml'
[IO.File]::WriteAllText($linPref, (Get-CfwSubconverterPrefWithToken $linPref), $utf8NoBOM)
Copy-Item -LiteralPath $scLinBin -Destination (Join-Path $linStage 'subconverter') -Force

$linSh = @'
#!/usr/bin/env bash
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
cd "$here"
port=$(awk -F= '/^port[[:space:]]*=/{gsub(/[^0-9]/,"",$2); print $2; exit}' pref.toml || echo 25500)
[ -n "$port" ] || port=25500
echo "Starting CFW Subconverter at http://127.0.0.1:${port}/"
exec "$here/subconverter"
'@
[IO.File]::WriteAllText((Join-Path $linStage 'start-subconverter.sh'), $linSh.Replace("`r`n", "`n"), $utf8NoBom)

$linTarName = "CFW.Subconverter.$Version.linux-amd64.tar.gz"
$wslDist = (wsl wslpath -a ($distDir -replace '\\', '/')).Trim()
$wslLinParent = (wsl wslpath -a ((Join-Path $stageRoot 'linux') -replace '\\', '/')).Trim()
$bashScript = @'
#!/usr/bin/env bash
set -euo pipefail
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
cp -a "__LIN_PARENT__/cfw-subconverter" "$tmp/cfw-subconverter"
find "$tmp/cfw-subconverter" -type d -exec chmod 0755 {} +
find "$tmp/cfw-subconverter" -type f -exec chmod 0644 {} +
chmod 0755 "$tmp/cfw-subconverter/subconverter" "$tmp/cfw-subconverter/start-subconverter.sh"
tar -I 'gzip -9' -C "$tmp" -cf "__DIST__/__TAR__" cfw-subconverter
(cd "__DIST__" && sha256sum "__TAR__" > "__TAR__.sha256" && sha256sum -c "__TAR__.sha256" && sha512sum "__TAR__" > "__TAR__.sha512" && sha512sum -c "__TAR__.sha512")
'@
$bashScript = $bashScript.Replace('__LIN_PARENT__', $wslLinParent).Replace('__DIST__', $wslDist).Replace('__TAR__', $linTarName).Replace("`r`n", "`n")
$linPackPath = Join-Path $stageRoot 'pack-linux.sh'
[IO.File]::WriteAllText($linPackPath, $bashScript + "`n", $utf8NoBom)
$wslPackPath = (wsl wslpath -a ($linPackPath -replace '\\', '/')).Trim()
wsl bash $wslPackPath
if ($LASTEXITCODE) { throw "Linux subconverter packaging failed ($LASTEXITCODE)" }

Remove-Item -Recurse -Force $stageRoot -ErrorAction SilentlyContinue
Get-Item -LiteralPath $winZip,"$winZip.sha256","$winZip.sha512",(Join-Path $distDir $linTarName),(Join-Path $distDir "$linTarName.sha256"),(Join-Path $distDir "$linTarName.sha512") | Select-Object Name,Length
