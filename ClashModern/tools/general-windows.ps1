param(
    [Parameter(Mandatory)][ValidateSet('FirewallStatus', 'FirewallAdd', 'FirewallRemove', 'TapInstall', 'TapRemove', 'Terminal')][string]$Action,
    [ValidateSet('Modern', 'Native', 'Classic', 'MIUIX')][string]$Edition = 'Modern',
    [string]$Request
)
$ErrorActionPreference = 'Stop'
# Shipped to end users, so it must run on the Windows PowerShell 5.1 that every Windows install already has.
function Get-CfwShell {
    $candidates = @()
    if ($env:ProgramW6432) { $candidates += (Join-Path $env:ProgramW6432 'PowerShell\7\pwsh.exe') }
    if ($env:ProgramFiles) { $candidates += (Join-Path $env:ProgramFiles 'PowerShell\7\pwsh.exe') }
    $candidates += (Join-Path $PSHOME 'pwsh.exe')
    $candidates += (Join-Path ([Environment]::GetFolderPath('Windows')) 'System32\WindowsPowerShell\v1.0\powershell.exe')
    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path -LiteralPath $candidate -PathType Leaf)) { return $candidate }
    }
    foreach ($cmdName in 'pwsh.exe', 'powershell.exe') {
        $cmd = Get-Command $cmdName -ErrorAction SilentlyContinue
        if ($cmd) { return $cmd.Source }
    }
    return 'powershell.exe'
}

$data = @{}
if ($Request) {
    $parsed = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Request)) | ConvertFrom-Json
    foreach ($property in $parsed.PSObject.Properties) { $data[$property.Name] = $property.Value }
}

$modern = $Edition -eq 'Modern'
$native = $Edition -eq 'Native'
$pf = [Environment]::GetFolderPath('ProgramFiles')
$winDir = [Environment]::GetFolderPath('Windows')
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$needAdmin = $Action -in 'FirewallAdd', 'FirewallRemove', 'TapInstall', 'TapRemove' -or ($Action -eq 'Terminal' -and $data.admin)

if ($needAdmin -and !$admin) {
    $scriptPath = $PSCommandPath
    if ($modern -and $PSScriptRoot -ne (Join-Path $pf 'ModernSparkle\native') -and $PSScriptRoot -ne (Join-Path $pf 'ClashModern\native')) {
        $serviceCopy = Join-Path $pf 'ClashModern Service\general-windows.ps1'
        if (Test-Path -LiteralPath $serviceCopy) { $scriptPath = $serviceCopy }
    } elseif ($native -and $PSScriptRoot -ne (Join-Path $pf 'ModernSparkle-Native\native') -and $PSScriptRoot -ne (Join-Path $pf 'CFW Native\native')) {
        $serviceCopy = Join-Path $pf 'CFW Native Service\general-windows.ps1'
        if (Test-Path -LiteralPath $serviceCopy) { $scriptPath = $serviceCopy }
    }
    $argList = "-NoProfile -ExecutionPolicy Bypass -File `"$scriptPath`" -Action $Action -Edition $Edition"
    if ($Request) { $argList += " -Request $Request" }
    $child = Start-Process (Get-CfwShell) -Verb RunAs -WindowStyle Hidden -ArgumentList $argList -Wait -PassThru
    if ($child.ExitCode) { throw "Windows operation failed ($($child.ExitCode))." }
    exit 0
}

if ($Action -like 'Firewall*') {
    if ($modern) {
        $defaultCore = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot 'mihomo.exe'))
        $serviceCore = [IO.Path]::GetFullPath((Join-Path $pf 'ClashModern Service\mihomo.exe'))
        $coresRoot = [IO.Path]::GetFullPath((Join-Path ([Environment]::GetFolderPath('ApplicationData')) 'modern\cores'))
        if ($data.cores) { $coresRoot = [IO.Path]::GetFullPath($data.cores) }
        if ($data.core) {
            $program = [IO.Path]::GetFullPath($data.core)
            $inCores = $program.StartsWith($coresRoot + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase) -and (Split-Path -Leaf $program) -ieq 'mihomo.exe'
            if ($program -ine $defaultCore -and $program -ine $serviceCore -and !$inCores) { throw 'Invalid Mihomo executable path.' }
        } else {
            $program = $defaultCore
        }
    } elseif ($native) {
        $defaultCore = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot 'mihomo.exe'))
        $serviceCore = [IO.Path]::GetFullPath((Join-Path $pf 'CFW Native Service\mihomo.exe'))
        $coresRoot = [IO.Path]::GetFullPath((Join-Path ([Environment]::GetFolderPath('ApplicationData')) 'CFW Native\cores'))
        if ($data.cores) { $coresRoot = [IO.Path]::GetFullPath($data.cores) }
        if ($data.core) {
            $program = [IO.Path]::GetFullPath($data.core)
            $inCores = $program.StartsWith($coresRoot + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase) -and (Split-Path -Leaf $program) -ieq 'mihomo.exe'
            if ($program -ine $defaultCore -and $program -ine $serviceCore -and !$inCores) { throw 'Invalid Mihomo executable path.' }
        } else {
            $program = $defaultCore
        }
    } else {
        $program = [IO.Path]::GetFullPath("$PSScriptRoot\..\static\files\win\x64\mihomo.exe")
    }
    $names = @("CFW-$Edition-Mihomo-TCP", "CFW-$Edition-Mihomo-UDP")
    # COM is ~5x faster than the NetSecurity module and works on inbox 5.1.
    $policy = New-Object -ComObject HNetCfg.FwPolicy2
    function Get-CfwFwRule($policyObj, $ruleName) {
        try { return $policyObj.Rules.Item($ruleName) } catch { return $null }
    }
    if ($Action -eq 'FirewallStatus') {
        $ok = 0
        foreach ($ruleName in $names) {
            $rule = Get-CfwFwRule $policy $ruleName
            if ($rule -and $rule.Enabled -and ([string]$rule.ApplicationName -ieq $program)) { $ok++ }
        }
        if ($ok -eq 2) { 'true' } else { 'false' }
        return
    }
    if ($Action -eq 'FirewallAdd' -and (!(Test-Path -LiteralPath $program -PathType Leaf) -or (Split-Path -Leaf $program) -notlike 'mihomo*.exe')) { throw 'Mihomo executable is missing.' }
    foreach ($ruleName in $names) {
        if (Get-CfwFwRule $policy $ruleName) { $policy.Rules.Remove($ruleName) }
    }
    if ($Action -eq 'FirewallAdd') {
        foreach ($pair in @(@('TCP', 6), @('UDP', 17))) {
            $rule = New-Object -ComObject HNetCfg.FwRule
            $rule.Name = "CFW-$Edition-Mihomo-$($pair[0])"
            $rule.Description = "Clash Core ($Edition, $($pair[0]))"
            $rule.ApplicationName = $program
            $rule.Protocol = $pair[1]
            $rule.Direction = 1
            $rule.Enabled = $true
            $rule.Action = 1
            $rule.Profiles = 6
            $policy.Rules.Add($rule)
        }
    }
    return
}

if ($Action -eq 'Terminal') {
    $port = [int]$data.port
    if ($port -lt 1 -or $port -gt 65535) { throw 'Set a mixed port before opening a terminal.' }
    $httpProxy = "http://127.0.0.1:$port"
    $socksProxy = "socks5://127.0.0.1:$port"
    $env:http_proxy = $env:https_proxy = $env:HTTP_PROXY = $env:HTTPS_PROXY = $httpProxy
    $env:all_proxy = $env:ALL_PROXY = $socksProxy
    $work = [Environment]::GetFolderPath('UserProfile')
    $cmdExe = Join-Path $winDir 'System32\cmd.exe'
    if (!(Test-Path -LiteralPath $cmdExe -PathType Leaf)) {
        $foundCmd = Get-Command cmd.exe -ErrorAction SilentlyContinue
        $cmdExe = if ($foundCmd) { $foundCmd.Source } else { $null }
    }
    $psExe = Get-CfwShell
    $wtCmd = Get-Command wt.exe -ErrorAction SilentlyContinue
    $wtExe = if ($wtCmd) { $wtCmd.Source } else { Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\wt.exe' }
    switch ($data.terminal) {
        'CMD' {
            if ($cmdExe) { Start-Process $cmdExe -WorkingDirectory $work }
            elseif ($psExe) { Start-Process $psExe -WorkingDirectory $work }
            else { throw 'No available CMD or PowerShell executable.' }
        }
        { $_ -in 'PowerShell', 'PowerShell 7' } {
            if ($psExe) { Start-Process $psExe -WorkingDirectory $work }
            elseif ($cmdExe) { Start-Process $cmdExe -WorkingDirectory $work }
            else { throw 'No available PowerShell or CMD executable.' }
        }
        'Windows Terminal' {
            if ($wtExe -and (Test-Path -LiteralPath $wtExe -PathType Leaf)) {
                Start-Process $wtExe -ArgumentList @('-w', 'new', 'new-tab', '--inheritEnvironment', '-d', ('"{0}"' -f $work)) -WorkingDirectory $work
            } elseif ($psExe) {
                Start-Process $psExe -WorkingDirectory $work
            } elseif ($cmdExe) {
                Start-Process $cmdExe -WorkingDirectory $work
            } else {
                throw 'No available terminal executable.'
            }
        }
        default { throw 'Unknown terminal.' }
    }
    return
}

$driver = if ($modern -or $native) { Join-Path $PSScriptRoot 'tap' } else { [IO.Path]::GetFullPath("$PSScriptRoot\..\static\files\win\common\tun2socks") }
function Get-CfwTap {
    $adapter = Get-NetAdapter -Name 'cfw-tap' -IncludeHidden -ErrorAction SilentlyContinue
    if ($adapter -and $adapter.InterfaceDescription -notlike '*TAP-Windows*') { throw 'cfw-tap is assigned to a different adapter.' }
    $adapter
}
$adapter = Get-CfwTap
if ($Action -eq 'TapRemove') {
    if ($adapter) {
        & (Join-Path $winDir 'System32\pnputil.exe') /remove-device $adapter.PnPDeviceID | Out-Null
        if ($LASTEXITCODE) { throw "Cannot remove cfw-tap ($LASTEXITCODE)." }
    }
    return
}

foreach ($key in 'ip', 'subnet', 'gateway') {
    $value = $data[$key] -as [IPAddress]
    if (!$value -or $value.AddressFamily -ne 'InterNetwork' -or $value.IPAddressToString -ne $data[$key]) { throw "Invalid IPv4 $key." }
}
if (!$adapter) {
    $before = @(Get-NetAdapter -IncludeHidden | ForEach-Object InterfaceGuid)
    & "$driver\amd64\tapinstall.exe" install "$driver\amd64\OemVista.inf" tap0901 | Out-Null
    if ($LASTEXITCODE -notin 0, 1) {
        & (Join-Path $winDir 'System32\pnputil.exe') /add-driver "$driver\amd64\OemVista.inf" /install | Out-Null
        if ($LASTEXITCODE -notin 0, 3010) { throw "Windows rejected the bundled TAP driver ($LASTEXITCODE)." }
        & "$driver\amd64\tapinstall.exe" install "$driver\amd64\OemVista.inf" tap0901 | Out-Null
        if ($LASTEXITCODE -notin 0, 1) { throw "Windows could not create the TAP adapter ($LASTEXITCODE)." }
    }
    for ($i = 0; $i -lt 30; $i++) {
        $fresh = @(Get-NetAdapter -IncludeHidden | Where-Object { $_.InterfaceDescription -like '*TAP-Windows*' -and $_.InterfaceGuid -notin $before })
        if ($fresh.Count -eq 1) { $fresh[0] | Rename-NetAdapter -NewName 'cfw-tap'; break }
        if ($fresh.Count -gt 1) { throw 'Windows reported more than one new TAP adapter.' }
        Start-Sleep -Milliseconds 400
    }
    $adapter = Get-CfwTap
    if (!$adapter) { throw 'Windows did not register the cfw-tap adapter.' }
}
$adapter | Enable-NetAdapter -Confirm:$false
& (Join-Path $winDir 'System32\netsh.exe') interface ipv4 set address name=cfw-tap static $data.ip $data.subnet $data.gateway | Out-Null
if ($LASTEXITCODE) { throw 'Could not set the TAP IPv4 address.' }
Set-DnsClientServerAddress -InterfaceIndex $adapter.ifIndex -ServerAddresses $data.ip
Set-NetIPInterface -InterfaceIndex $adapter.ifIndex -AddressFamily IPv4 -InterfaceMetric 1
