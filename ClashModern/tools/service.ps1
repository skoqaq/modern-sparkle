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
function Test-CfwSecureLogDir([string]$Path) {
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if (!$item -or !$item.PSIsContainer) { return $false }
    if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { return $false }
    $acl = Get-Acl -LiteralPath $Path
    if (!$acl.AreAccessRulesProtected) { return $false }
    $owner = $acl.GetOwner([Security.Principal.SecurityIdentifier]).Value
    if ($owner -notin @('S-1-5-18','S-1-5-32-544')) { return $false }
    $rules = @($acl.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier]))
    if ($rules.Count -lt 2 -or $rules.Count -gt 3) { return $false }
    $readMask = [int][Security.AccessControl.FileSystemRights]::ReadAndExecute -bor [int][Security.AccessControl.FileSystemRights]::Synchronize
    $seen = @{}
    foreach ($rule in $rules) {
        if ($rule.IsInherited) { return $false }
        if ($rule.AccessControlType -ne [Security.AccessControl.AccessControlType]::Allow) { return $false }
        $id = $rule.IdentityReference.Value
        if ($id -eq 'S-1-5-18' -or $id -eq 'S-1-5-32-544') {
            if ($rule.FileSystemRights -ne [Security.AccessControl.FileSystemRights]::FullControl) { return $false }
        } elseif ($id -eq 'S-1-5-32-545') {
            # Normal users may hold an explicit read-only ACE so the GUI can
            # display service logs; any write or elevated right is rejected.
            $rights = [int]$rule.FileSystemRights
            if (($rights -band (-bnot $readMask)) -ne 0) { return $false }
            if (($rights -band $readMask) -eq 0) { return $false }
        } else { return $false }
        $seen[$id] = $true
    }
    return ($seen.ContainsKey('S-1-5-18') -and $seen.ContainsKey('S-1-5-32-544'))
}
function Initialize-CfwSecureLogDir([string]$Product) {
    $base = [Environment]::GetFolderPath('CommonApplicationData')
    if ([string]::IsNullOrWhiteSpace($base) -or !(Test-Path -LiteralPath $base -PathType Container)) { throw 'ProgramData directory is unavailable.' }
    $baseItem = Get-Item -LiteralPath $base -Force
    if (($baseItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw 'ProgramData must not be a reparse point.' }
    $current = $base
    $full = [Security.AccessControl.FileSystemRights]::FullControl
    $inherit = [Security.AccessControl.InheritanceFlags]::ContainerInherit -bor [Security.AccessControl.InheritanceFlags]::ObjectInherit
    $prop = [Security.AccessControl.PropagationFlags]::None
    $allow = [Security.AccessControl.AccessControlType]::Allow
    foreach ($part in @('ModernSparkle',$Product,'Service','Logs')) {
        $current = Join-Path $current $part
        if (Test-Path -LiteralPath $current) {
            $item = Get-Item -LiteralPath $current -Force
            if (!$item.PSIsContainer -or (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) { throw "Unsafe service log path: $current" }
            if (!(Test-CfwSecureLogDir $current)) { throw "Unsafe service log directory permissions: $current" }
        } else {
            $null = [IO.Directory]::CreateDirectory($current)
            $acl = New-Object System.Security.AccessControl.DirectorySecurity
            $acl.SetAccessRuleProtection($true,$false)
            $acl.SetOwner((New-Object Security.Principal.SecurityIdentifier('S-1-5-32-544')))
            foreach ($sidText in @('S-1-5-18','S-1-5-32-544')) {
                $sid = New-Object Security.Principal.SecurityIdentifier($sidText)
                $rule = New-Object Security.AccessControl.FileSystemAccessRule($sid,$full,$inherit,$prop,$allow)
                $acl.AddAccessRule($rule)
            }
            # Read-only ACE so normal users can view service logs in the GUI.
            $readSid = New-Object Security.Principal.SecurityIdentifier('S-1-5-32-545')
            $readRule = New-Object Security.AccessControl.FileSystemAccessRule($readSid,[Security.AccessControl.FileSystemRights]::ReadAndExecute,$inherit,$prop,$allow)
            $acl.AddAccessRule($readRule)
            Set-Acl -LiteralPath $current -AclObject $acl
            if (!(Test-CfwSecureLogDir $current)) { throw "Failed to secure service log directory: $current" }
        }
    }
    return $current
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

$null = Initialize-CfwSecureLogDir 'ClashModern'
try {
    if (![Diagnostics.EventLog]::SourceExists($name)) { [Diagnostics.EventLog]::CreateEventSource($name,'Application') }
} catch {
    Write-Warning "Could not register Event Log source: $_"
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
