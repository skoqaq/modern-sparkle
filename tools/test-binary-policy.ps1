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
    Assert-True ($d.Role -eq 'project-derived' -and $d.Action -eq 'sign') 'go-tun2socks must be preship-signed project-derived'
    Assert-CfwBinaryPolicy -Path $goTun | Out-Null
}
if (Test-Path -LiteralPath $loopback) {
    $d = Get-CfwBinaryDecision -Path $loopback
    Assert-True ($d.Role -eq 'project-derived' -and $d.Action -eq 'append-sign') 'EnableLoopback must be preship dual-signed project-derived'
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
    $policy = Get-CfwBinaryPolicy
    Assert-True ($null -ne $policy.sourceProvenance) 'manifest carries a sourceProvenance section'
    $upstream = @($policy.projectDerived[0].upstreamHashes)
    Assert-True ($upstream.Count -ge 2) 'mihomo upstream hashes pinned for both architectures'

    # 2 MiB filler for first-party size-bound tests.
    $filler = [byte[]]::new(2MB)

    $unknown = Join-Path $tmp 'mystery-third-party.exe'
    [IO.File]::WriteAllBytes($unknown, [byte[]](1, 2, 3))
    Assert-Denied { Get-CfwBinaryDecision -Path $unknown } 'Unknown binary' 'unknown binary rejected'

    $tampered = Join-Path $tmp 'wintun.dll'
    [IO.File]::WriteAllBytes($tampered, [byte[]](1, 2, 3))
    Assert-Denied { Get-CfwBinaryDecision -Path $tampered } 'hash mismatch' 'third-party tamper rejected'

    # First-party: a tiny file with a trusted name must NOT authorize signing.
    $tiny = Join-Path $tmp 'ModernSparkle.exe'
    [IO.File]::WriteAllBytes($tiny, [byte[]](1, 2, 3))
    Assert-Denied { Get-CfwBinaryDecision -Path $tiny } 'size bound' 'first-party filename alone must not authorize signing'

    $first = Join-Path $tmp 'ModernSparkle.exe'
    [IO.File]::WriteAllBytes($first, $filler)
    $d = Get-CfwBinaryDecision -Path $first
    Assert-True ($d.Role -eq 'first-party' -and $d.Action -eq 'sign') 'project executable recognized with plausible size'
    $ps1 = Join-Path $tmp 'service.ps1'
    [IO.File]::WriteAllText($ps1, 'Write-Host ok')
    $d = Get-CfwBinaryDecision -Path $ps1
    Assert-True ($d.Role -eq 'first-party') 'project script recognized'

    # Project-derived mihomo: without evidence it must be refused.
    $mihomo = Join-Path $tmp 'mihomo.exe'
    [IO.File]::WriteAllBytes($mihomo, $filler)
    Assert-Denied { Get-CfwBinaryDecision -Path $mihomo } 'provenance|upstream' 'unverified mihomo.exe refused'
    # A fake provenance record whose pre-brand hash is a pinned upstream hash and whose
    # post-brand hash matches the file classifies as project-derived.
    $mihomoHash = (Get-FileHash $mihomo -Algorithm SHA256).Hash.ToLowerInvariant()
    $prov = [PSCustomObject]@{
        schema = 1; tool = 'brand-core.ps1'; coreName = 'mihomo.exe'
        preBrandSha256 = $upstream[0].sha256
        postBrandSha256 = $mihomoHash
        upstreamSource = $upstream[0].source
    }
    [IO.File]::WriteAllText("$mihomo.provenance.json", (ConvertTo-Json $prov))
    $d = Get-CfwBinaryDecision -Path $mihomo
    Assert-True ($d.Role -eq 'project-derived' -and $d.Action -eq 'sign') 'mihomo with provenance record recognized'
    # Tampered provenance (post-brand hash mismatch) must be refused.
    $tamperedMihomo = [byte[]]::new(1MB)
    $tamperedMihomo[$tamperedMihomo.Length - 1] = 255
    [IO.File]::WriteAllBytes($mihomo, $tamperedMihomo)
    Assert-Denied { Get-CfwBinaryDecision -Path $mihomo } 'provenance|upstream' 'tampered mihomo refused'

    # Stage placement: first-party files must live at manifest-approved relative paths.
    $stage = Join-Path $tmp 'stage'
    New-Item -ItemType Directory -Force -Path "$stage/resources/maintenance" | Out-Null
    Copy-Item $ps1 "$stage/resources/maintenance/maintenance.ps1"
    Assert-Denied { Assert-CfwFirstPartyPlacement -Bundle $stage -Paths @($ps1) } 'outside|not inside|expectedRelPaths' 'wrong placement refused'
    $good = Join-Path $stage 'resources/maintenance/MihomoService.exe'
    [IO.File]::WriteAllBytes($good, $filler)
    Assert-CfwFirstPartyPlacement -Bundle $stage -Paths @($good)

    # Signing bypass records must be machine-readable and complete. Use a self-contained
    # minimal unsigned PE as the stand-in so the Authenticode dry-run sees NotSigned, not
    # UnknownError (which correctly fails closed for garbage files); this works on clean CI
    # runners without the local reference tree.
    $bypassDir = Join-Path $tmp 'bypass'
    New-Item -ItemType Directory -Force -Path $bypassDir | Out-Null
    $unsignedExe = Join-Path $bypassDir 'ModernSparkle.exe'
    $peStub = [byte[]]::new(2MB)
    $peStub[0] = 0x4D; $peStub[1] = 0x5A
    [BitConverter]::GetBytes([int]0x80).CopyTo($peStub, 0x3C)
    $peStub[0x80] = 0x50; $peStub[0x81] = 0x45
    $peStub[0x84] = 0x64; $peStub[0x85] = 0x86
    [BitConverter]::GetBytes([uint16]0x20B).CopyTo($peStub, 0x98)
    [IO.File]::WriteAllBytes($unsignedExe, $peStub)
    $verifyScript = Join-Path $repoRoot 'tools/verify-binary-policy.ps1'
    # Unsigned first-party without a bypass record must fail the gate; with a record it passes.
    Assert-Denied { & $verifyScript -Path $unsignedExe -Authenticode -RequireBypassRecords } 'SIGNING-BYPASS' 'unsigned without bypass record must fail the gate'
    & $verifyScript -Path $unsignedExe -Authenticode | Out-Null
    $record = Write-CfwSigningBypass -Directory $bypassDir -Reason 'self-test' -Files @($unsignedExe) -Warning 'test warning'
    Assert-True (Test-Path -LiteralPath $record) 'bypass record written'
    $parsed = Get-Content -LiteralPath $record -Raw | ConvertFrom-Json
    Assert-True ($parsed.entries.Count -eq 1 -and $parsed.reason -eq 'self-test') 'bypass record parses with entry'
    & $verifyScript -Path $unsignedExe -Authenticode -RequireBypassRecords | Out-Null
} finally {
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Host 'binary-policy self-test: OK'
