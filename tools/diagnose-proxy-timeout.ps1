#Requires -Version 7.0
# Read-only proxy/service diagnostic. Does not set ProxyEnable, TUN, routes, or sc stop/delete.
[CmdletBinding()]
param(
    [switch]$QuerySc
)

$ErrorActionPreference = 'Stop'
Write-Host '=== proxy/service diagnostic (read-only) ==='
Write-Host 'refusing: system proxy writes, TUN, route, sc stop/delete'

$names = @('CFWMihomoClassic', 'CFWMihomoMIUIX', 'CFWNativeMihomo', 'CFWModernMihomo')
foreach ($n in $names) {
    $svc = Get-Service -Name $n -ErrorAction SilentlyContinue
    if ($svc) {
        Write-Host ("service {0}: Status={1} StartType={2}" -f $n, $svc.Status, $svc.StartType)
        if ($QuerySc) {
            & sc.exe qc $n
            if ($LASTEXITCODE) { Write-Host "sc qc $n exit $LASTEXITCODE" }
        }
    } else {
        Write-Host "service ${n}: absent"
    }
}

$proxyKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
$ie = Get-ItemProperty -LiteralPath $proxyKey -ErrorAction SilentlyContinue
if ($ie) {
    Write-Host ("IE ProxyEnable={0} ProxyServer={1}" -f $ie.ProxyEnable, $ie.ProxyServer)
} else {
    Write-Host 'IE proxy key: missing'
}

Write-Host 'timeout tree: docs/test/PROXY_TIMEOUT_DIAG.md'
Write-Host 'if UI timeout: identify method (90s vs 10min vs 12s engine vs 5s delay) before changing settings'
