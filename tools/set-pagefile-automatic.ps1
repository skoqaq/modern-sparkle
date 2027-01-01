#Requires -Version 7.0
# Enable Windows managed pagefile (requires Administrator). Reboot may be required.
$ErrorActionPreference = 'Stop'
$admin = (New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin) {
    $p = Start-Process -FilePath (Get-Command pwsh).Source -Verb RunAs -ArgumentList @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $PSCommandPath
    ) -Wait -PassThru
    exit $p.ExitCode
}
$cs = Get-CimInstance -ClassName Win32_ComputerSystem
if ($cs.AutomaticManagedPagefile) {
    Write-Host 'AutomaticManagedPagefile already true'
    exit 0
}
Set-CimInstance -InputObject $cs -Property @{ AutomaticManagedPagefile = $true }
foreach ($p in Get-CimInstance Win32_PageFileSetting -ErrorAction SilentlyContinue) {
    Remove-CimInstance -InputObject $p
}
$cs2 = Get-CimInstance Win32_ComputerSystem
Write-Host "AutomaticManagedPagefile=$($cs2.AutomaticManagedPagefile)"
Write-Host 'Reboot recommended if builds still hit error 1455 (pagefile commit).'