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

# SIG # Begin signature block
# MIInVAYJKoZIhvcNAQcCoIInRTCCJ0ECAQExDzANBglghkgBZQMEAgEFADB5Bgor
# BgEEAYI3AgEEoGswaTA0BgorBgEEAYI3AgEeMCYCAwEAAAQQH8w7YFlLCE63JNLG
# KX7zUQIBAAIBAAIBAAIBAAIBADAxMA0GCWCGSAFlAwQCAQUABCC225MhowT2n/hK
# 0io9Gh/rn4VP0gThCKdb2GksQASAqKCCIAgwggXJMIIEsaADAgECAhAbtY8lKt8j
# AEkoya49fu0nMA0GCSqGSIb3DQEBDAUAMH4xCzAJBgNVBAYTAlBMMSIwIAYDVQQK
# ExlVbml6ZXRvIFRlY2hub2xvZ2llcyBTLkEuMScwJQYDVQQLEx5DZXJ0dW0gQ2Vy
# dGlmaWNhdGlvbiBBdXRob3JpdHkxIjAgBgNVBAMTGUNlcnR1bSBUcnVzdGVkIE5l
# dHdvcmsgQ0EwHhcNMjEwNTMxMDY0MzA2WhcNMjkwOTE3MDY0MzA2WjCBgDELMAkG
# A1UEBhMCUEwxIjAgBgNVBAoTGVVuaXpldG8gVGVjaG5vbG9naWVzIFMuQS4xJzAl
# BgNVBAsTHkNlcnR1bSBDZXJ0aWZpY2F0aW9uIEF1dGhvcml0eTEkMCIGA1UEAxMb
# Q2VydHVtIFRydXN0ZWQgTmV0d29yayBDQSAyMIICIjANBgkqhkiG9w0BAQEFAAOC
# Ag8AMIICCgKCAgEAvfl4+ObVgAxknYYblmRnPyI6HnUBfe/7XGeMycxca6mR5rlC
# 5SBLm9qbe7mZXdmbgEvXhEArJ9PoujC7Pgkap0mV7ytAJMKXx6fumyXvqAoAl4Va
# qp3cKcniNQfrcE1K1sGzVrihQTib0fsxf4/gX+GxPw+OFklg1waNGPmqJhCrKtPQ
# 0WeNG0a+RzDVLnLRxWPa52N5RH5LYySJhi40PylMUosqp8DikSiJucBb+R3Z5yet
# /5oCl8HGUJKbAiy9qbk0WQq/hEr/3/6zn+vZnuCYI+yma3cWKtvMrTscpIfcRnNe
# GWJoRVfkkIJCu0LW8GHgwaM9ZqNd9BjuiMmNF0UpmTJ1AjHuKSbIawLmtWJFfzcV
# WiNoidQ+3k4nsPBADLxNF8tNorMe0AZa3faTz1d1mfX6hhpneLO/lv403L3nUlbl
# s+V1e9dBkQXcXWnjlQ1DufyDljmVe2yAWk8TcsbXfSl6RLpSpCrVQUYJIP4ioLZb
# MI28iQzV13D4h1L92u+sUS4Hs07+0AnacO+Y+lbmbdu1V0vc5SwlFcieLnhO+Nqc
# noYsylfzGuXIkosagpZ6w7xQEmnYDlpGizrrJvojybawgb5CAKT41v4wLsfSRvbl
# jnX98sy50IdbzAYQYLuDNbdeZ95H7JlI8aShFf6tjGKOOVVPORa5sWOd/7cCAwEA
# AaOCAT4wggE6MA8GA1UdEwEB/wQFMAMBAf8wHQYDVR0OBBYEFLahVDkCw6A/joq8
# +tT4HKbROg79MB8GA1UdIwQYMBaAFAh2zcsH/yT2xc3tu5C84oQ3RnX3MA4GA1Ud
# DwEB/wQEAwIBBjAvBgNVHR8EKDAmMCSgIqAghh5odHRwOi8vY3JsLmNlcnR1bS5w
# bC9jdG5jYS5jcmwwawYIKwYBBQUHAQEEXzBdMCgGCCsGAQUFBzABhhxodHRwOi8v
# c3ViY2Eub2NzcC1jZXJ0dW0uY29tMDEGCCsGAQUFBzAChiVodHRwOi8vcmVwb3Np
# dG9yeS5jZXJ0dW0ucGwvY3RuY2EuY2VyMDkGA1UdIAQyMDAwLgYEVR0gADAmMCQG
# CCsGAQUFBwIBFhhodHRwOi8vd3d3LmNlcnR1bS5wbC9DUFMwDQYJKoZIhvcNAQEM
# BQADggEBAFHCoVgWIhCL/IYx1MIy01z4S6Ivaj5N+KsIHu3V6PrnCA3st8YeDrJ1
# BXqxC/rXdGoABh+kzqrya33YEcARCNQOTWHFOqj6seHjmOriY/1B9ZN9DbxdkjuR
# mmW60F9MvkyNaAMQFtXx0ASKhTP5N+dbLiZpQjy6zbzUeulNndrnQ/tjUoCFBMQl
# lVXwfqefAcVbKPjgzoZwpic7Ofs4LphTZSJ1Ldf23SIikZbr3WjtP6MZl9M7JYjs
# NhI9qX7OAo0FmpKnJ25FspxihjcNpDOO16hO0EoXQ0zF8ads0h5YbBRRfopUofbv
# n3l6XYGaFpAP4bvxSgD5+d2+7arszgowggY3MIIEH6ADAgECAhA37gf31IWd86D4
# R6bxgRoSMA0GCSqGSIb3DQEBCwUAMFYxCzAJBgNVBAYTAlBMMSEwHwYDVQQKExhB
# c3NlY28gRGF0YSBTeXN0ZW1zIFMuQS4xJDAiBgNVBAMTG0NlcnR1bSBDb2RlIFNp
# Z25pbmcgMjAyMSBDQTAeFw0yNjEyMTMwNjQ3MjNaFw0yNzEyMTMwNjQ3MjJaMF0x
# CzAJBgNVBAYTAkNOMREwDwYDVQQIDAhTaGFuZ2hhaTERMA8GA1UEBwwIU2hhbmdo
# YWkxEzARBgNVBAoMCkNIRU4gSklBUUkxEzARBgNVBAMMCkNIRU4gSklBUUkwggGi
# MA0GCSqGSIb3DQEBAQUAA4IBjwAwggGKAoIBgQDUmvf9KSVSduqhnGsXwIkvFo9D
# nzHEjrtAygHoArTQpVTIaGtxSaOYB+8n9F6Ufx3Aw1DPMb9QJ0mvyDmz8Uqs9zuN
# ddpaSrAVZgdDFelR+IaSK7/EcnW9Mcg7bzCugglitekjuC/xeJfo/8HHelPMcIJd
# HP3dgEjOBAHm5rvpfaZl3ytxEN2RjfV+wWV8HIv6qq410V7kaGANvqRWv3aEPwnc
# G53j7edGqHvv1fAqovLqkfkxERpwazwPyymRxUXo/Xa9TTYLJhgmbWYLJIMu6ocB
# jzWpzkbmLbFev9Bzb71vYdcN7SczOU7vRfMVZcCE9UyE/vqeFHTrsMVNvbv9be/9
# 8wE2U8UPWjQUsRHIoHgeeAgdsFxBpdn6DDajoZ6YtNksP0QPkcmqIV0lZjjpD2aL
# N0/klpI/e7P9eXabfxkkI2POj9X6OmSNYFoMSCtPnBf5ojl+rUWJSBZk6zXVGAQ7
# lxVUJMhD4oQvn8wXM7cUiznrimGB6ZZv4w9g41MCAwEAAaOCAXgwggF0MAwGA1Ud
# EwEB/wQCMAAwPQYDVR0fBDYwNDAyoDCgLoYsaHR0cDovL2Njc2NhMjAyMS5jcmwu
# Y2VydHVtLnBsL2Njc2NhMjAyMS5jcmwwcwYIKwYBBQUHAQEEZzBlMCwGCCsGAQUF
# BzABhiBodHRwOi8vY2NzY2EyMDIxLm9jc3AtY2VydHVtLmNvbTA1BggrBgEFBQcw
# AoYpaHR0cDovL3JlcG9zaXRvcnkuY2VydHVtLnBsL2Njc2NhMjAyMS5jZXIwHwYD
# VR0jBBgwFoAU3XRdTADbe5+gdMqxbvc8wDLAcM0wHQYDVR0OBBYEFEmYWEQoJPM7
# hRZDH6oB6zD8WIRyMEsGA1UdIAREMEIwCAYGZ4EMAQQBMDYGCyqEaAGG9ncCBQEE
# MCcwJQYIKwYBBQUHAgEWGWh0dHBzOi8vd3d3LmNlcnR1bS5wbC9DUFMwEwYDVR0l
# BAwwCgYIKwYBBQUHAwMwDgYDVR0PAQH/BAQDAgeAMA0GCSqGSIb3DQEBCwUAA4IC
# AQBw64cOChhXlfJdAYvbd8dH6cBC+sgivV4bEez/qmpg/JIZN8HFn/8H2ZUkcxm2
# +Hkxe1lgtmAUor647UFnxAuSc07kxlvBCmgEbNsqzzNwwzVN4aehrAk+IiMFNIkq
# KdZx7RGKdPwsz29nceC87Ru+gFNUU+ycourPgCTwAc6HXA18DDS+6vs2Rw1+4IpZ
# CVk9pwm2cutGapvMrIeMrsIdzMrUF2tA/tRHrDXRBRSwz/1Of61uvEZh/fmnI8vv
# GsKaNop2YL8lFfUMRF0b3GnQ3b+1Wh3LohLGj2K+7HbUacS+ezPDOcQhOorPJXXJ
# juTemOBjZKUqHUctZkeJWp/XRf13a+GG7pscNex0QCOvnhtAFprWLtL400M1wgxR
# hUvlyf+ME+nTt34eqol9Zxs25tvWN36RLSUr4YD67yiWUankQ2A1+vOEd3qtZwOk
# C21n3GLzpr7D5NNxiE0EY1kZMbwOJixDNFmrfxpoVEgo7VdZEt3UWgpu9yUhwrjU
# 6jQEATTh9gXLZwUuJRZjmvamOVyAushLwh6tzo5KQVRu7E2XwoO6/QH23iBZcQ3N
# vqdjbd7YaYWdgSOVKMdEkWR9XJFRUU9SXG1SDx7O/vhuAFGTS6RSADYEChGo7AH3
# KN+CAQnCfu0yTp4hf9WFjmVpbLUwsjXRCJkZf9ryN2J/JTCCBoIwggRqoAMCAQIC
# ECjwd8EcNr3+X3QyR3AnLgMwDQYJKoZIhvcNAQEMBQAwVjELMAkGA1UEBhMCUEwx
# ITAfBgNVBAoTGEFzc2VjbyBEYXRhIFN5c3RlbXMgUy5BLjEkMCIGA1UEAxMbQ2Vy
# dHVtIFRpbWVzdGFtcGluZyAyMDIxIENBMB4XDTI2MDMxMTA3MzQ1NFoXDTM2MDIy
# NzA3MzQ1NFowUDELMAkGA1UEBhMCUEwxITAfBgNVBAoMGEFzc2VjbyBEYXRhIFN5
# c3RlbXMgUy5BLjEeMBwGA1UEAwwVQ2VydHVtIFRpbWVzdGFtcCAyMDI2MIICIjAN
# BgkqhkiG9w0BAQEFAAOCAg8AMIICCgKCAgEAuL3N8HD7EjXaGLYX241AE05JORMi
# LXd+6HcOJbJsjnf3ZsF8nDq07vMOztSo/+t6NV/jEVNTdc04+y44WQ/lI8WydbCf
# dUkv42E2Gy66O9ixC1pCe82jXCTjqt5ODCzUvw4UR0prGDKpPjM5DHzWYvA1lKpc
# 1T1Gtv2gAlYkXgzJ3P4LV5u7QPT6+Aze2oBDxNTbTd+qAoI+oh0eWhoWof17JH7y
# 2embLaGec3n1k62ay4d5HB/mJM6GWF/R3+qqq4s5IgY+AZUvUePlcFSjHY4Tu1BG
# v6X/HE1svo67AE7gBrYRu7FiDftyle/mLb+VMvg0BIH925/1bh+MDdGj4Y/5sLni
# fY5iIzcKrzP3Z6PHwXkdY7Z7j/vl4L3kH20zD96rvXT0YPJbb7a63kGfSjwxclMR
# GTLKy1ZupydSSiYD3up+IMLC+la44x19M6Sxd71L7EPE4loJuLJOK+A+6XFxP619
# BNFcGvlTC0+9z4g2dp84SKXNUcDXW2/6kdzKWvLEFzTxxSKF/+22qRlLRubHdXFB
# rLy6iFpOnT/8QID29gZbnVIp0kwmFe8rIh0EvLxZg1yFO3zJEhO/0B3GD0moa6OH
# 5Oc/VtbdpCMW2USXtLOA14jw5UD8IkBZZS5FPcC71Og6kfL9+WuuSeE3iF4TDv/o
# gsy/gdKyPRhnii0CAwEAAaOCAVAwggFMMHUGCCsGAQUFBwEBBGkwZzA7BggrBgEF
# BQcwAoYvaHR0cDovL3N1YmNhLnJlcG9zaXRvcnkuY2VydHVtLnBsL2N0c2NhMjAy
# MS5jZXIwKAYIKwYBBQUHMAGGHGh0dHA6Ly9zdWJjYS5vY3NwLWNlcnR1bS5jb20w
# HwYDVR0jBBgwFoAUvlQCL79AbHNDzqwJJU6eQ0Qa7uAwDAYDVR0TAQH/BAIwADA5
# BgNVHR8EMjAwMC6gLKAqhihodHRwOi8vc3ViY2EuY3JsLmNlcnR1bS5wbC9jdHNj
# YTIwMjEuY3JsMBYGA1UdJQEB/wQMMAoGCCsGAQUFBwMIMA4GA1UdDwEB/wQEAwIH
# gDAiBgNVHSAEGzAZMAgGBmeBDAEEAjANBgsqhGgBhvZ3AgUBCzAdBgNVHQ4EFgQU
# IzlqKKuaEqekp/If+UWav43+ggMwDQYJKoZIhvcNAQEMBQADggIBAGb+k5usC95O
# pgU8JK2HE1XAEdNbhN+4FBjYoYJ0yUfoAuNU9h/ZcBE0YxNdJxHQlDb9zYvEumgc
# eFHDEV/d33fcOEVLXrmtiPqI9JAqbjWtz0AylMKMx2ZqLVor2jzvSk7NPMtGFYVU
# jGb7lB/63hXnPXi0+hSwBZ19EoPVnO/N97kAeUT2vE5lwZE6JQvGzcR1/tknxFkj
# SPMP2O6PagRfZdLsFUq40IrVbSHWaNqm/TbzKqjxS1mHn/UhvjxjKnzwENhKGHk9
# IZRS5Lm1hdV9x24g8F7c901NhFh1PlU3GTAuCMzMhyv/pIfZ96MUkOOcLGO9cu5q
# sSsmD8h0j6Fd0YgENU4a/XOuQXiS2hC8VkinkMgBiHQbDJSFzzuqqflRphOPb6LK
# IENI2HtoYKuS4CeqDtCHt+uFf5CEwZ4n1Kkumcbvqo3zmEvKO9hHqBFiItOPwbh/
# GOpXjTT9u4/DSsGj3IlnKr/xwZ0I4s85h/2ql59Nytkp472mD5QkfHxQAFtpOqLN
# HGbyxRITJxxwIIWEiK3cAj/fAa5I4AN6IDrvo1xDv52w/Thi/O903ulNk3KDrvZa
# kEMl2DR4i0eXjKia814g5aHWqzhCo5bpMjw5yyLi5INMuivEtQOcFPApDPOnF3Vh
# Ry0SBGHfZHQn0WQWR4Su4lT3hGWMWvW4MIIGuTCCBKGgAwIBAgIRAJmjgAomVTtl
# q9xuhKaz6jkwDQYJKoZIhvcNAQEMBQAwgYAxCzAJBgNVBAYTAlBMMSIwIAYDVQQK
# ExlVbml6ZXRvIFRlY2hub2xvZ2llcyBTLkEuMScwJQYDVQQLEx5DZXJ0dW0gQ2Vy
# dGlmaWNhdGlvbiBBdXRob3JpdHkxJDAiBgNVBAMTG0NlcnR1bSBUcnVzdGVkIE5l
# dHdvcmsgQ0EgMjAeFw0yMTA1MTkwNTMyMThaFw0zNjA1MTgwNTMyMThaMFYxCzAJ
# BgNVBAYTAlBMMSEwHwYDVQQKExhBc3NlY28gRGF0YSBTeXN0ZW1zIFMuQS4xJDAi
# BgNVBAMTG0NlcnR1bSBDb2RlIFNpZ25pbmcgMjAyMSBDQTCCAiIwDQYJKoZIhvcN
# AQEBBQADggIPADCCAgoCggIBAJ0jzwQwIzvBRiznM3M+Y116dbq+XE26vest+L7k
# 5n5TeJkgH4Cyk74IL9uP61olRsxsU/WBAElTMNQI/HsE0uCJ3VPLO1UufnY0qDHG
# 7yCnJOvoSNbIbMpT+Cci75scCx7UsKK1fcJo4TXetu4du2vEXa09Tx/bndCBfp47
# zJNsamzUyD7J1rcNxOw5g6FJg0ImIv7nCeNn3B6gZG28WAwe0mDqLrvU49chyKIc
# 7gvCjan3GH+2eP4mYJASflBTQ3HOs6JGdriSMVoD1lzBJobtYDF4L/GhlLEXWgrV
# Q9m0pW37KuwYqpY42grp/kSYE4BUQrbLgBMNKRvfhQPskDfZ/5GbTCyvlqPN+0OE
# DmYGKlVkOMenDO/xtMrMINRJS5SY+jWCi8PRHAVxO0xdx8m2bWL4/ZQ1dp0/JhUp
# HEpABMc3eKax8GI1F03mSJVV6o/nmmKqDE6TK34eTAgDiBuZJzeEPyR7rq30yOVw
# 2DvetlmWssewAhX+cnSaaBKMEj9O2GgYkPJ16Q5Da1APYO6n/6wpCm1qUOW6Ln1J
# 6tVImDyAB5Xs3+JriasaiJ7P5KpXeiVV/HIsW3ej85A6cGaOEpQA2gotiUqZSkoQ
# UjQ9+hPxDVb/Lqz0tMjp6RuLSKARsVQgETwoNQZ8jCeKwSQHDkpwFndfCceZ/OfC
# UqjxAgMBAAGjggFVMIIBUTAPBgNVHRMBAf8EBTADAQH/MB0GA1UdDgQWBBTddF1M
# ANt7n6B0yrFu9zzAMsBwzTAfBgNVHSMEGDAWgBS2oVQ5AsOgP46KvPrU+Bym0ToO
# /TAOBgNVHQ8BAf8EBAMCAQYwEwYDVR0lBAwwCgYIKwYBBQUHAwMwMAYDVR0fBCkw
# JzAloCOgIYYfaHR0cDovL2NybC5jZXJ0dW0ucGwvY3RuY2EyLmNybDBsBggrBgEF
# BQcBAQRgMF4wKAYIKwYBBQUHMAGGHGh0dHA6Ly9zdWJjYS5vY3NwLWNlcnR1bS5j
# b20wMgYIKwYBBQUHMAKGJmh0dHA6Ly9yZXBvc2l0b3J5LmNlcnR1bS5wbC9jdG5j
# YTIuY2VyMDkGA1UdIAQyMDAwLgYEVR0gADAmMCQGCCsGAQUFBwIBFhhodHRwOi8v
# d3d3LmNlcnR1bS5wbC9DUFMwDQYJKoZIhvcNAQEMBQADggIBAHWIWA/lj1AomlOf
# EOxD/PQ7bcmahmJ9l0Q4SZC+j/v09CD2csX8Yl7pmJQETIMEcy0VErSZePdC/eAv
# Sxhd7488x/Cat4ke+AUZZDtfCd8yHZgikGuS8mePCHyAiU2VSXgoQ1MrkMuqxg8S
# 1FALDtHqnizYS1bIMOv8znyJjZQESp9RT+6NH024/IqTRsRwSLrYkbFq4VjNn/KV
# 3Xd8dpmyQiirZdrONoPSlCRxCIi54vQcqKiFLpeBm5S0IoDtLoIe21kSw5tAnWPa
# zS6sgN2oXvFpcVVpMcq0C4x/CLSNe0XckmmGsl9z4UUguAJtf+5gE8GVsEg/ge3j
# HGTYaZ/MyfujE8hOmKBAUkVa7NMxRSB1EdPFpNIpEn/pSHuSL+kWN/2xQBJaDFPr
# 1AX0qLgkXmcEi6PFnaw5T17UdIInA58rTu3mefNuzUtse4AgYmxEmJDodf8NbVcU
# 6VdjWtz0e58WFZT7tST6EWQmx/OoHPelE77lojq7lpsjhDCzhhp4kfsfszxf9g2h
# oCtltXhCX6NqsqwTT7xe8LgMkH4hVy8L1h2pqGLT2aNCx7h/F95/QvsTeGGjY7ds
# sMzq/rSshFQKLZ8lPb8hFTmiGDJNyHga5hZ59IGynk08mHhBFM/0MLeBzlAQq1ut
# NjQprztZ5vv/NJy8ua9AGbwkMWkOMIIGuTCCBKGgAwIBAgIRAOf/acc7Nc5LkSbY
# dHxopYcwDQYJKoZIhvcNAQEMBQAwgYAxCzAJBgNVBAYTAlBMMSIwIAYDVQQKExlV
# bml6ZXRvIFRlY2hub2xvZ2llcyBTLkEuMScwJQYDVQQLEx5DZXJ0dW0gQ2VydGlm
# aWNhdGlvbiBBdXRob3JpdHkxJDAiBgNVBAMTG0NlcnR1bSBUcnVzdGVkIE5ldHdv
# cmsgQ0EgMjAeFw0yMTA1MTkwNTMyMDdaFw0zNjA1MTgwNTMyMDdaMFYxCzAJBgNV
# BAYTAlBMMSEwHwYDVQQKExhBc3NlY28gRGF0YSBTeXN0ZW1zIFMuQS4xJDAiBgNV
# BAMTG0NlcnR1bSBUaW1lc3RhbXBpbmcgMjAyMSBDQTCCAiIwDQYJKoZIhvcNAQEB
# BQADggIPADCCAgoCggIBAOkSHwQ17bldesWmlUG+imV/TnfRbSV102aO2/hhKH9/
# t4NAoVoipzu0ePujH67y8iwlmWuhqRR4xLeLdPxolEL55CzgUXQaq+Qzr5Zk7ySb
# Nl/GZloFiYwuzwWS2AVgLPLCZd5DV8QTF+V57Y6lsdWTrrl5dEeMfsxhkjM2eOXa
# bwfLy6UH2ZHzAv9bS/SmMo1PobSx+vHWST7c4aiwVRvvJY2dWRYpTipLEu/XqQnq
# hUngFJtnjExqTokt4HyzOsr2/AYOm8YOcoJQxgvc26+LAfXHiBkbQkBdTfHak4DP
# 3UlYolICZHL+XSzSXlsRgqiWD4MypWGU4A13xiHmaRBZowS8FET+QAbMiqBaHDM3
# Y6wohW07yZ/mw9ZKu/KmVIAEBhrXesxifPB+DTyeWNkeCGq4IlgJr/Ecr1px6/1Q
# Ptj66yvXl3uauzPPGEXUk6vUym6nZyE1IGXI45uGVI7XqvCt99WuD9LNop9Kd1Lm
# zBGGvxucOo0lj1M3IRi8FimAX3krunSDguC5HgD75nWcUgdZVjm/R81VmaDPEP25
# Wj+C1reicY5CPckLGBjHQqsJe7jJz1CJXBMUtZs10cVKMEK3n/xD2ku5GFWhx0K6
# eFwe50xLUIZD9GfT7s/5/MyBZ1Ep8Q6H+GMuudDwF0mJitk3G8g6EzZprfMQMc3D
# AgMBAAGjggFVMIIBUTAPBgNVHRMBAf8EBTADAQH/MB0GA1UdDgQWBBS+VAIvv0Bs
# c0POrAklTp5DRBru4DAfBgNVHSMEGDAWgBS2oVQ5AsOgP46KvPrU+Bym0ToO/TAO
# BgNVHQ8BAf8EBAMCAQYwEwYDVR0lBAwwCgYIKwYBBQUHAwgwMAYDVR0fBCkwJzAl
# oCOgIYYfaHR0cDovL2NybC5jZXJ0dW0ucGwvY3RuY2EyLmNybDBsBggrBgEFBQcB
# AQRgMF4wKAYIKwYBBQUHMAGGHGh0dHA6Ly9zdWJjYS5vY3NwLWNlcnR1bS5jb20w
# MgYIKwYBBQUHMAKGJmh0dHA6Ly9yZXBvc2l0b3J5LmNlcnR1bS5wbC9jdG5jYTIu
# Y2VyMDkGA1UdIAQyMDAwLgYEVR0gADAmMCQGCCsGAQUFBwIBFhhodHRwOi8vd3d3
# LmNlcnR1bS5wbC9DUFMwDQYJKoZIhvcNAQEMBQADggIBALiTWXfJTBX9lAcIoKd6
# oCzwQZOfARQkt0OmiQ390yEqMrStHmpfycggfPGlBHdMDDYhHDVTGyvY+WIbdsIW
# pJ1BNRt9pOrpXe8HMR5sOu71AWOqUqfEIXaHWOEs0UWmVs8mJb4lKclOHV8oSoR0
# p3GCX2tVO+XF8Qnt7E6fbkwZt3/AY/C5KYzFElU7TCeqBLuSagmM0X3Op56EVIMM
# /xlWRaDgRna0hLQze5mYHJGv7UuTCOO3wC1bzeZWdlPJOw5v4U1/AljsNLgWZaGR
# FuBwdF62t6hOKs86v+jPIMqFPwxNJN/ou22DqzpP+7TyYNbDocrThlEN9D2xvvtB
# XyYqA7jhYY/fW9edUqhZUmkUGM++Mvz9lyT/nBdfaKqM5otK0U5H8hCSL4SGfjOV
# yBWbbZlUIE8X6XycDBRRKEK0q5JTsaZksoKabFAyRKJYgtObwS1UPoDGcmGirwSe
# GMQTJSh+WR5EXZaEWJVA6ZZPBlGvjgjFYaQ0kLq1OitbmuXZmX7Z70ks9h/elK0A
# 8wOg8oiNVd3o1bb59ms1QF4OjZ45rkWfsGuz8ctB9/leCuKzkx5Rt1WAOsXy7E7p
# ws+9k+jrePrZKw2DnmlNaT19QgX2I+hFtvhC6uOhj/CgjVEA4q1i1OJzpoAmre7z
# dEg+kZcFIkrDHgokA5mcIMK1MYIGojCCBp4CAQEwajBWMQswCQYDVQQGEwJQTDEh
# MB8GA1UEChMYQXNzZWNvIERhdGEgU3lzdGVtcyBTLkEuMSQwIgYDVQQDExtDZXJ0
# dW0gQ29kZSBTaWduaW5nIDIwMjEgQ0ECEDfuB/fUhZ3zoPhHpvGBGhIwDQYJYIZI
# AWUDBAIBBQCggYQwGAYKKwYBBAGCNwIBDDEKMAigAoAAoQKAADAZBgkqhkiG9w0B
# CQMxDAYKKwYBBAGCNwIBBDAcBgorBgEEAYI3AgELMQ4wDAYKKwYBBAGCNwIBFTAv
# BgkqhkiG9w0BCQQxIgQgBJYJOcTkoTZxRtFqvaqrNPeFvTe9Y2bPcM015gBJ14Uw
# DQYJKoZIhvcNAQEBBQAEggGAV1u0bjstqNBwE3/28AZLweLWBxUfNAL18nmfp8RG
# Fe5l/JCK8H3iA7RvrPsI6l3KLp/OoVMwpwaJWgFSGM5m+Lv3TuhWgJZ9Oi3MtiyQ
# jvF4P7qsqB/64cbS1FuQB+EKyuBZUZWooYYO4BBB+TlQ7x0ozwSDhTP4vWVdvHVi
# Y316O4Jwns85juec8p6zxe170lDTL022hvTMIrgB1msHAJ6ptuIRxLlZw0kVs3dl
# TZSdB7UToOEwLNB0rNSbpCRibkwUevhHMxeC4/k7r9W36Zuj/muRudzB91TxHQw9
# 4K1hHTBJ/CKh7jvEFsUTF1gxhgJO+eg52GERENE+8nabGa79CdbfO7Q6Gq80gS7U
# y+1WvVYl3NiTMqcSeIE5ruXDZKlTSzyDXmx70l1OZtdf+rz5CybAJBBUFEZhG6XR
# zTWfOBNHCnwVd6dufZc3Mr2FvL6ROgxKs4t7lSiGR0xkSSRhkN/wcGIyLwQaS1Ay
# g4ZODWUbvuqP04EYjWcC9LLXoYIEAjCCA/4GCSqGSIb3DQEJBjGCA+8wggPrAgEB
# MGowVjELMAkGA1UEBhMCUEwxITAfBgNVBAoTGEFzc2VjbyBEYXRhIFN5c3RlbXMg
# Uy5BLjEkMCIGA1UEAxMbQ2VydHVtIFRpbWVzdGFtcGluZyAyMDIxIENBAhAo8HfB
# HDa9/l90MkdwJy4DMA0GCWCGSAFlAwQCAgUAoIIBVjAaBgkqhkiG9w0BCQMxDQYL
# KoZIhvcNAQkQAQQwHAYJKoZIhvcNAQkFMQ8XDTI3MDEwMjA1NDYyOFowNwYLKoZI
# hvcNAQkQAi8xKDAmMCQwIgQghb6Q4QrSQ418ySi2r0iwmrIIF3zs+LASbFjTkQUl
# xDwwPwYJKoZIhvcNAQkEMTIEMFZV+5TEKsjyd9vhGVsgpqrfZbnc+5lqFb/iRf5N
# SmcGzQRhdJs1BIkGSNtDxkFEQDCBnwYLKoZIhvcNAQkQAgwxgY8wgYwwgYkwgYYE
# FFcUaEEMqFrzQk75FkpRNhD0042YMG4wWqRYMFYxCzAJBgNVBAYTAlBMMSEwHwYD
# VQQKExhBc3NlY28gRGF0YSBTeXN0ZW1zIFMuQS4xJDAiBgNVBAMTG0NlcnR1bSBU
# aW1lc3RhbXBpbmcgMjAyMSBDQQIQKPB3wRw2vf5fdDJHcCcuAzANBgkqhkiG9w0B
# AQEFAASCAgAAORWNGiFrq+DSx6/Z9v9GYHcU71QAVqWJdDJlgoY0lt81qhy2vi1u
# AkydnRlAulemOMdovhYydECHMnML9epTrlQ8AwXuLC0Z0///iVTjYbYwS3vatyvU
# sybqyrXjLR0W1mVtmJriH6d+1VH49dDMisX2xjmwpx28EqUHhma37JvLD//yjPo9
# E5agIBF/4YQMr8x4JslqBp00urS2WAjXXmKYZPUw7O/s43F0NA7/f3mtVQS8N/n8
# kLPpEjvcMfKnsJDbafMgvQ9psgI2PTa7mszaF2BgU/mF87ZoIFFs9uJYO6FwNtv6
# 1em2DdTDJFyIHHe+bLogmfJUelsq5ByW1bE4FZ36ytqtFaaxs0qil5OgE4B0wGS1
# zX5Wa+TjG+Lm4nV97VD3QAddKwlRvl2IszEWVPciSuP5QndF3ItaHdCMaVzTaPju
# /byXK0e7SgVbczrqZkj/yuXhQATh+ESTyVsz4dn+iFpZGdo4rXJLOuA05XHDnh1o
# KAOjj0g6k5aS5oVtqHPfeahdOKz/pOWhHerdLje0l3MmtyeidOOf/fi5TEGVz9G7
# XWYydktcBjnWMLiWgynw9F+uZsIlvMhrdHSP4CNol/bgFzCd9ZThHLLVKDedUopt
# nAmTPm3i/xXhMfofULkCbuqalAUqKTmgjULDwkym7/3lV3Qu64zhMg==
# SIG # End signature block
