#Requires -Version 7.0
# Read-only/low-risk P-05: subconverter convert URL + bridge tests. No system proxy/service/registry.
# Full HTTP convert requires a real subconverter PE under CFW_SUBCONVERTER_DIR (not bundled in git).
param(
    [string]$SubconverterDir = $env:CFW_SUBCONVERTER_DIR
)

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
. (Join-Path $root '.build-tool/scripts/resolve-build-tool.lib.ps1')
$layout = Get-CfwBuildToolLayout -Root $root
$go = if ($layout.Go.Path) { Join-Path $layout.Go.Path 'bin/go.exe' } else { $null }
if (-not $go -or -not (Test-Path -LiteralPath $go)) { throw 'Go toolchain not found (resolve-build-tool)' }

Write-Host '=== P-05 profiles-convert smoke (isolated) ==='
Write-Host "repo: $root"
Write-Host 'phase 1: Go unit tests (convert URL, asset discovery, no user-writable paths)'
Push-Location (Join-Path $root 'ClashNative\bridge')
& $go test -run 'Subconverter|BuildSubconverterConvert' -count=1 -v 2>&1
$goExit = $LASTEXITCODE
Pop-Location
if ($goExit -ne 0) { exit $goExit }

if (-not $SubconverterDir) {
    $SubconverterDir = Join-Path $root 'subconverter'
}
$bin = Join-Path $SubconverterDir 'subconverter.exe'
$pref = Join-Path $SubconverterDir 'pref.toml'
if (-not (Test-Path $bin) -or -not (Test-Path $pref)) {
    Write-Host "phase 2: SKIP — no subconverter PE at $bin (fetch via ClashElectron/fetch-subconverter.ps1 into dist or set CFW_SUBCONVERTER_DIR)"
    Write-Host 'P-05 partial: unit gates only'
    exit 0
}

Write-Host "phase 2: subconverter /version on 127.0.0.1 (ephemeral port from pref.toml or override)"
$port = 25510 + ([int](Get-Random -Maximum 80))
$work = Join-Path $env:TEMP "cfw-subconv-smoke-$port"
New-Item -ItemType Directory -Force -Path $work | Out-Null
$prefCopy = Join-Path $work 'pref.toml'
@(Get-Content -LiteralPath $pref) -replace '(?m)^port\s*=.*', "port = $port" | Set-Content -LiteralPath $prefCopy -Encoding ascii
$proc = Start-Process -FilePath $bin -ArgumentList @('-f', $prefCopy) -WorkingDirectory $work -PassThru -WindowStyle Hidden
try {
    $deadline = (Get-Date).AddSeconds(15)
    $ok = $false
    while ((Get-Date) -lt $deadline) {
        try {
            $ver = Invoke-RestMethod -Uri "http://127.0.0.1:$port/version" -TimeoutSec 2
            Write-Host "version: $($ver | ConvertTo-Json -Compress)"
            $ok = $true
            break
        }
        catch { Start-Sleep -Milliseconds 400 }
    }
    if (-not $ok) { throw "subconverter did not answer on port $port" }
    # Synthetic minimal subscription (no real provider); subconverter may return errors — we only log status.
    $sampleUrl = 'https://example.com/fake-sub.yaml'
    $conv = "http://127.0.0.1:$port/sub?target=clash&url=$([uri]::EscapeDataString($sampleUrl))"
    try {
        $resp = Invoke-WebRequest -Uri $conv -TimeoutSec 20 -UseBasicParsing
        Write-Host "convert HTTP $($resp.StatusCode) length=$($resp.RawContentLength)"
    }
    catch {
        Write-Host "convert request completed with: $($_.Exception.Message) (acceptable for fake URL)"
    }
}
finally {
    if ($proc -and -not $proc.HasExited) { Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue }
    Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
}
Write-Host 'P-05 done (no system proxy/registry touched)'