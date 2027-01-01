#Requires -Version 7.0
$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $repoRoot 'ClashElectron/sign-policy.ps1')

function Assert-True([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw "ASSERTION FAILED: $Message" }
}
function Assert-Denied([scriptblock]$Block, [string]$MessagePattern, [string]$Label) {
    try { & $Block | Out-Null }
    catch {
        if ($_.Exception.Message -notmatch $MessagePattern) {
            throw "ASSERTION FAILED ($Label): expected /$MessagePattern/, got '$($_.Exception.Message)'"
        }
        return
    }
    throw "ASSERTION FAILED ($Label): expected an exception"
}

$ref = Join-Path $repoRoot '.build/cfw-0.20.21-reference/app/resources/static/files/win'
$wintun = Join-Path $ref 'x64/wintun.dll'
$goTun = Join-Path $ref 'x64/go-tun2socks.exe'
$loopback = Join-Path $ref 'common/EnableLoopback.exe'
$tapinstall = Join-Path $ref 'common/tun2socks/amd64/tapinstall.exe'
if (Test-Path -LiteralPath $wintun) {
    $d = Get-CfwBinaryDecision -Path $wintun
    Assert-True ($d.Role -eq 'third-party' -and $d.Action -eq 'preserve') 'wintun must be preserved third-party'
    Assert-CfwBinaryPolicy -Path $wintun | Out-Null
}
if (Test-Path -LiteralPath $goTun) {
    $d = Get-CfwBinaryDecision -Path $goTun
    Assert-True ($d.Role -eq 'third-party' -and $d.Action -eq 'hash-only') 'go-tun2socks must be hash-only third-party'
    Assert-CfwBinaryPolicy -Path $goTun | Out-Null
}
if (Test-Path -LiteralPath $loopback) {
    $d = Get-CfwBinaryDecision -Path $loopback
    Assert-True ($d.Role -eq 'third-party' -and $d.Action -eq 'preserve') 'EnableLoopback must be preserved third-party'
    Assert-CfwBinaryPolicy -Path $loopback | Out-Null
}
if (Test-Path -LiteralPath $tapinstall) {
    $d = Get-CfwBinaryDecision -Path $tapinstall
    Assert-True ($d.Role -eq 'third-party' -and $d.Action -eq 'preserve') 'tapinstall must be preserved third-party'
    Assert-CfwBinaryPolicy -Path $tapinstall | Out-Null
}

$tmp = Join-Path ([IO.Path]::GetTempPath()) ("cfw-policy-test-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path $tmp | Out-Null
try {
    $unknown = Join-Path $tmp 'mystery-third-party.exe'
    [IO.File]::WriteAllBytes($unknown, [byte[]](1, 2, 3))
    Assert-Denied { Get-CfwBinaryDecision -Path $unknown } 'Unknown binary' 'unknown binary rejected'

    $tampered = Join-Path $tmp 'wintun.dll'
    [IO.File]::WriteAllBytes($tampered, [byte[]](1, 2, 3))
    Assert-Denied { Get-CfwBinaryDecision -Path $tampered } 'hash mismatch' 'third-party tamper rejected'

    $first = Join-Path $tmp 'ModernSparkle.exe'
    [IO.File]::WriteAllBytes($first, [byte[]](1, 2, 3))
    $d = Get-CfwBinaryDecision -Path $first
    Assert-True ($d.Role -eq 'first-party' -and $d.Action -eq 'sign') 'project executable recognized'
    $ps1 = Join-Path $tmp 'service.ps1'
    [IO.File]::WriteAllText($ps1, 'Write-Host ok')
    $d = Get-CfwBinaryDecision -Path $ps1
    Assert-True ($d.Role -eq 'first-party') 'project script recognized'
} finally {
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Host 'binary-policy self-test: OK'
