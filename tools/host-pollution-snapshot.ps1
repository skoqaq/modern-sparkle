#Requires -Version 7.0
param(
    [string]$Label = 'baseline',
    [string]$OutDir = (Join-Path $env:TEMP 'opencode\host-pollution')
)
$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$anchor = Join-Path $env:USERPROFILE '.config\clash\profiles\1796993576388.yml'
$snap = [ordered]@{
    label = $Label
    capturedAt = (Get-Date).ToString('o')
    anchorProfileSha256 = if (Test-Path $anchor) { (Get-FileHash -LiteralPath $anchor -Algorithm SHA256).Hash } else { $null }
    internetSettings = Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' -ErrorAction SilentlyContinue |
        Select-Object ProxyEnable, ProxyServer, ProxyOverride, AutoConfigURL
    envProxy = [ordered]@{
        HTTP_PROXY = $env:HTTP_PROXY
        HTTPS_PROXY = $env:HTTPS_PROXY
        ALL_PROXY = $env:ALL_PROXY
    }
    services = @(
        'CFWModernMihomo', 'CFWNativeMihomo', 'CFWMihomoClassic', 'CFWMihomoMIUIX'
    ) | ForEach-Object {
        $svc = Get-Service -Name $_ -ErrorAction SilentlyContinue
        if ($svc) { [ordered]@{ name = $_.ToString(); status = $svc.Status.ToString() } }
    }
    mihomoProcs = @(Get-Process -Name mihomo -ErrorAction SilentlyContinue | ForEach-Object {
        [ordered]@{ id = $_.Id; path = $_.Path }
    })
}
$path = Join-Path $OutDir "$Label-$(Get-Date -Format 'yyyyMMdd-HHmmss').json"
$snap | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $path -Encoding utf8
Write-Output $path