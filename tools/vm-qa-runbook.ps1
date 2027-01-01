#Requires -Version 7.0
# Run INSIDE VMware guest after restoring snapshot **win10** (admin). Host must not be used for L2.
# Copy repo or dist installers + tools/provision-isolated-legacy.ps1 into VM first.
param(
    [ValidateSet('Modern', 'Native', 'Classic', 'MIUIX', 'All')]
    [string]$Product = 'All',
    [string]$LegacyClone = '',
    [switch]$SkipL2
)
$ErrorActionPreference = 'Stop'
$repo = if ($PSScriptRoot -match 'clashforwindows') { Split-Path (Split-Path $PSScriptRoot) } else { 'D:\gerenxiangmu\clashforwindows' }
if (-not $LegacyClone) {
    & (Join-Path $repo 'tools\provision-isolated-legacy.ps1')
    $LegacyClone = Join-Path $env:TEMP 'opencode\cfw-legacy-clone'
}
$before = & (Join-Path $repo 'tools\host-pollution-snapshot.ps1') -Label vm-pre
$results = @()
function Test-Step([string]$Name, [scriptblock]$Action) {
    try {
        & $Action
        $results += [ordered]@{ step = $Name; ok = $true }
        Write-Host "PASS $Name"
    } catch {
        $results += [ordered]@{ step = $Name; ok = $false; err = $_.Exception.Message }
        Write-Host "FAIL $Name :: $($_.Exception.Message)"
        throw
    }
}
if ($Product -in 'Modern', 'All') {
    $cmHome = Join-Path $env:TEMP "cm-modern-$([guid]::NewGuid().ToString('N'))"
    New-Item -ItemType Directory -Force -Path $cmHome | Out-Null
    $portable = Get-ChildItem (Join-Path $repo 'dist\ClashModern\ModernSparkle-*-windows-x64-setup.exe') -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($portable) {
        Test-Step 'modern-install-silent' {
            Start-Process -FilePath $portable.FullName -ArgumentList '/VERYSILENT /NORESTART /SUPPRESSMSGBOXES' -Wait | Out-Null
        }
    }
    if (-not $SkipL2) {
        Test-Step 'modern-core-flow' {
            $env:PYTHONUTF8 = '1'
            python (Join-Path $repo 'ClashModern\tests\e2e\core_flow.py') --windows
        }
    }
}
if ($Product -in 'Native', 'All') {
    if (-not $SkipL2) {
        Test-Step 'native-core-flow' {
            $env:PYTHONUTF8 = '1'
            $dir = Join-Path $repo 'ClashNative\desktop\build\windows\x64\runner\Release'
            python (Join-Path $repo 'ClashNative\tests\core_flow.py') $dir --windows
        }
    }
}
$after = & (Join-Path $repo 'tools\host-pollution-snapshot.ps1') -Label vm-post
$report = Join-Path $env:TEMP 'opencode\vm-qa-report.json'
[ordered]@{ before = $before; after = $after; results = $results } | ConvertTo-Json -Depth 5 |
    Set-Content -LiteralPath $report -Encoding utf8
Write-Host "report: $report"