param(
    [ValidateSet('service-install', 'service-remove', 'service-start', 'service-stop', 'service-status')][string]$Action,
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

$homeDir = $env:CFW_MODERN_HOME
if ([string]::IsNullOrWhiteSpace($homeDir)) { $homeDir = $env:CFW_NATIVE_HOME }

$name = 'CFWModernMihomo'
$programFiles = [Environment]::GetFolderPath('ProgramFiles')
$default = Join-Path $programFiles 'ModernSparkle\native'
$legacyDefault = Join-Path $programFiles 'ClashModern\native'
# Custom installations keep the service executables in an administrator-owned location.
$dir = if ($PSScriptRoot -eq $default -or $PSScriptRoot -eq $legacyDefault) { $PSScriptRoot } else { Join-Path $programFiles 'ClashModern Service' }
$helper = Join-Path $dir 'clashmodern-service.exe'
$key = "HKLM:\SYSTEM\CurrentControlSet\Services\$name"
$service = Get-Service $name -ErrorAction SilentlyContinue
$sc = Join-Path ([Environment]::SystemDirectory) 'sc.exe'

if ($Action -eq 'service-status') {
    $out = & $sc query $name 2>$null
    if ($out -match 'RUNNING') { 'true' } else { 'false' }
    exit 0
}

if ($Action -in 'service-start', 'service-stop') {
    if ($Action -eq 'service-stop' -and !$service) { exit 0 }
    $registered = (Get-ItemProperty $key).ImagePath
    $wanted = '"{0}" service-host "{1}"' -f $helper, $homeDir
    if ($registered -ne $wanted) { throw 'This service belongs to another ClashModern data directory.' }
    if ($Action -eq 'service-start') {
        Start-Service $name
        $service.WaitForStatus('Running', [TimeSpan]::FromSeconds(12))
    } else {
        Stop-Service $name
        $service.WaitForStatus('Stopped', [TimeSpan]::FromSeconds(12))
    }
    exit 0
}

if (!(Test-Path -LiteralPath $helper)) { throw 'Reinstall ClashModern to restore the Windows service runtime.' }
if ($Request -and $PSScriptRoot -ne $dir) { throw 'Elevated registration must run from the installed service runtime.' }

if (!$Request) {
    $user = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $data = @{ home = $homeDir; sid = $user } | ConvertTo-Json -Compress
    $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($data))
    $params = "-NoProfile -ExecutionPolicy Bypass -File `"${dir}\service.ps1`" $Action $encoded"
    $proc = Start-Process (Get-CfwShell) -Verb RunAs -ArgumentList $params -PassThru -Wait
    if ($proc.ExitCode) { throw "Service registration failed ($($proc.ExitCode))." }
    exit 0
}

$data = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Request)) | ConvertFrom-Json
$sid = (New-Object Security.Principal.SecurityIdentifier($data.sid)).Value
if ([string]::IsNullOrWhiteSpace($data.home) -or $data.home -match '[\x00-\x1f"]' -or $data.home -notmatch '^[A-Za-z]:\\') { throw 'Invalid data directory.' }
$cmd = '"{0}" service-host "{1}"' -f $helper, $data.home

if ($service -and (Get-ItemProperty $key).ImagePath -ne $cmd) { throw 'Another user owns the installed service.' }

if ($Action -eq 'service-remove') {
    if ($service) {
        Stop-Service $name
        & $sc delete $name | Out-Null
        if ($LASTEXITCODE) { throw 'Could not remove the service.' }
    }
    exit 0
}

if (!$service) {
    # Use the SCM API through New-Service to preserve both quoted paths in ImagePath.
    New-Service -Name $name -DisplayName 'ClashModern Mihomo' -BinaryPathName $cmd -StartupType Manual | Out-Null
    try {
        $sddl = ((& $sc sdshow $name) | Where-Object { $_ -match '^D:' }).Trim()
        $ace = "(A;;CCLCSWRPWPLOCRRC;;;$sid)"
        $audit = $sddl.IndexOf('S:')
        if ($audit -ge 0) { $sddl = $sddl.Insert($audit, $ace) } else { $sddl += $ace }
        & $sc sdset $name $sddl | Out-Null
        if ($LASTEXITCODE) { throw 'Could not grant start and stop access.' }
    } catch {
        & $sc delete $name | Out-Null
        throw
    }
} else {
    $svcProps = Get-ItemProperty -LiteralPath $key -ErrorAction SilentlyContinue
    $objName = if ($svcProps) { [string]$svcProps.ObjectName } else { '' }
    $hasPrivs = $svcProps -and ($null -ne $svcProps.PSObject.Properties['RequiredPrivileges'])
    if (!$objName.Equals('LocalSystem', [StringComparison]::OrdinalIgnoreCase) -or $hasPrivs) {
        $wasRunning = $service.Status -eq 'Running'
        $migrationFailed = $false
        try {
            if ($wasRunning) {
                Stop-Service $name
                $service.WaitForStatus('Stopped', [TimeSpan]::FromSeconds(15))
            }
            & $sc config $name obj= LocalSystem | Out-Null
            if ($LASTEXITCODE) { throw 'Could not switch service account to LocalSystem.' }
            & $sc sidtype $name none | Out-Null
            if ($LASTEXITCODE) { throw 'Could not reset service SID type.' }
            if ($hasPrivs -and $null -ne (Get-ItemProperty -LiteralPath $key -Name RequiredPrivileges -ErrorAction SilentlyContinue)) {
                Remove-ItemProperty -LiteralPath $key -Name RequiredPrivileges -ErrorAction Stop
            }
        } catch {
            $migrationFailed = $true
            throw
        } finally {
            if ($wasRunning) {
                try {
                    Start-Service $name -ErrorAction Stop
                    $service.WaitForStatus('Running', [TimeSpan]::FromSeconds(15))
                } catch {
                    if (-not $migrationFailed) { throw }
                    Write-Warning "Could not restart service '$name': $_"
                }
            }
            $service.Dispose()
        }
    }
}
