param(
    [Parameter(Mandatory)][ValidateSet('Install','Remove','Stage','Activate','Rollback')][string]$Action,
    [string]$OwnerSid,
    [string]$ConfigDir,
    [string]$Tag
)
$ErrorActionPreference = 'Stop'
# Shipped to end users, so it must run on the Windows PowerShell 5.1 that every Windows install already has.
function Test-CfwSameDirectory([string]$Left, [string]$Right) {
    if (!$Left) { return $false }
    $a = [IO.Path]::GetFullPath($Left).TrimEnd('\','/')
    $b = [IO.Path]::GetFullPath($Right).TrimEnd('\','/')
    return $a.Equals($b, [StringComparison]::OrdinalIgnoreCase)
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
function Get-CfwXmlWithoutLogPath([string]$Text) {
    return [regex]::Replace($Text,'<logpath>.*?</logpath>','<logpath></logpath>')
}
$root = Split-Path (Split-Path $PSScriptRoot)
$root = [IO.Path]::GetFullPath($root)
$edition = $null
foreach ($variant in 'Classic','MIUIX') {
    $title = "CFW Mihomo $variant"
    $key = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\CFWMihomo${variant}_is1"
    $installed = Get-ItemPropertyValue -LiteralPath $key -Name InstallLocation -ErrorAction SilentlyContinue
    $programFiles = [Environment]::GetFolderPath('ProgramFiles')
    if ((Test-CfwSameDirectory $installed $root) -or
        (Test-CfwSameDirectory (Join-Path $programFiles $title) $root) -or
        (Test-CfwSameDirectory (Join-Path $programFiles "ModernSparkle-$variant") $root)) {
        $edition = $title
        $name = "CFWMihomo$variant"
        break
    }
}
if (!$edition) { throw 'Cannot match this directory to an installed CFW Mihomo edition.' }
# Privilege boundary: the SYSTEM service wrapper, its XML, and the mihomo core
# all live under the install root. Inno allows a custom install directory, and
# a directory outside Program Files can be writable by unprivileged users,
# which would turn service registration and core staging into a local
# privilege escalation. Refuse everything except removal outside that root.
if ($Action -ne 'Remove') {
    $pfRoot = [Environment]::GetFolderPath('ProgramFiles').TrimEnd('\','/')
    $installRoot = $root.TrimEnd('\','/')
    $inside = $installRoot.Equals($pfRoot,[StringComparison]::OrdinalIgnoreCase) -or $installRoot.StartsWith(($pfRoot + '\'),[StringComparison]::OrdinalIgnoreCase)
    if (!$inside) { throw 'Service maintenance requires the app to be installed under Program Files. Reinstall to the default location.' }
}
$wrapper = Join-Path $PSScriptRoot 'MihomoService.exe'
$xmlPath = [IO.Path]::ChangeExtension($wrapper,'xml')
$core = Join-Path $root 'resources\static\files\win\x64\mihomo.exe'
$previous = "$core.previous"
$gate = [Threading.Mutex]::new($false,"Global\$name-Maintenance")
if (!$gate.WaitOne(0)) { throw 'Another maintenance operation is running.' }
function Invoke-SC([string[]]$Arguments) {
    & (Join-Path ([Environment]::GetFolderPath('Windows')) 'System32\sc.exe') @Arguments
    if ($LASTEXITCODE) { throw "Service operation failed ($LASTEXITCODE)." }
}
function Remove-ServiceEntry {
    [CmdletBinding(SupportsShouldProcess)]
    param()
    # The script is driven non-interactively by the app, so the confirmation
    # prompt is disabled at the call sites; -WhatIf stays available.
    if (-not $PSCmdlet.ShouldProcess($name, 'Remove service entry')) { return }
    $svc = Get-Service -Name $name -ErrorAction SilentlyContinue
    if ($svc) {
        if ($svc.Status -ne 'Stopped') {
            $svc.Stop()
            $svc.WaitForStatus('Stopped',[TimeSpan]::FromSeconds(30))
        }
        $svc.Dispose()
        Invoke-SC @('delete',$name)
    }
    if (Test-Path -LiteralPath $xmlPath) { [IO.File]::Delete($xmlPath) }
}
try {
    if ($Action -eq 'Remove') { Remove-ServiceEntry -Confirm:$false; return }
    if ($Action -eq 'Install') {
        $sid = [Security.Principal.SecurityIdentifier]::new($OwnerSid)
        $dir = [IO.Path]::GetFullPath($ConfigDir)
        if (!(Test-Path -LiteralPath (Join-Path $dir 'config.yaml') -PathType Leaf)) { throw 'Configuration directory is missing.' }
        $logDir = Initialize-CfwSecureLogDir 'ClashElectron'
        $escaped = [Security.SecurityElement]::Escape($dir)
        $escapedLog = [Security.SecurityElement]::Escape($logDir)
        $binary = [Security.SecurityElement]::Escape($core)
        $xml = "<service><id>$name</id><name>$edition</name><description>Mihomo proxy core</description><executable>$binary</executable><arguments>-d &quot;$escaped&quot;</arguments><workingdirectory>$escaped</workingdirectory><logpath>$escapedLog</logpath><log mode=""roll""></log><stoptimeout>10 sec</stoptimeout></service>"
        if (Get-Service -Name $name -ErrorAction SilentlyContinue) {
            $existingXml = [IO.File]::ReadAllText($xmlPath)
            if ($existingXml -ne $xml) {
                if ((Get-CfwXmlWithoutLogPath $existingXml) -ne (Get-CfwXmlWithoutLogPath $xml)) { throw 'Uninstall the existing service before changing its profile directory.' }
                [IO.File]::WriteAllText($xmlPath,$xml)
            }
            $svcKey = "HKLM:\SYSTEM\CurrentControlSet\Services\$name"
            $svcProps = Get-ItemProperty -LiteralPath $svcKey -ErrorAction SilentlyContinue
            $objName = if ($svcProps) { [string]$svcProps.ObjectName } else { '' }
            $hasPrivs = $svcProps -and ($null -ne $svcProps.PSObject.Properties['RequiredPrivileges'])
            if (!$objName.Equals('LocalSystem', [StringComparison]::OrdinalIgnoreCase) -or $hasPrivs) {
                $existingSvc = Get-Service -Name $name -ErrorAction SilentlyContinue
                $wasRunning = $existingSvc -and ($existingSvc.Status -eq 'Running')
                try {
                    if ($wasRunning) {
                        Stop-Service -Name $name
                        $existingSvc.WaitForStatus('Stopped',[TimeSpan]::FromSeconds(15))
                    }
                    Invoke-SC @('config',$name,'obj=','LocalSystem')
                    Invoke-SC @('sidtype',$name,'none')
                    if ($hasPrivs) {
                        Remove-ItemProperty -LiteralPath $svcKey -Name RequiredPrivileges -ErrorAction SilentlyContinue
                    }
                    if ($wasRunning) {
                        Start-Service -Name $name
                        $existingSvc.WaitForStatus('Running',[TimeSpan]::FromSeconds(15))
                    }
                } finally {
                    if ($existingSvc) { $existingSvc.Dispose() }
                }
            }
            return
        }
        [IO.File]::WriteAllText($xmlPath,$xml)
        try {
            New-Service -Name $name -BinaryPathName ('"{0}"' -f $wrapper) -DisplayName $edition -StartupType Manual | Out-Null
            if (![Diagnostics.EventLog]::SourceExists($name)) { [Diagnostics.EventLog]::CreateEventSource($name,'Application') }
            $sddl = ((& (Join-Path ([Environment]::GetFolderPath('Windows')) 'System32\sc.exe') sdshow $name) -match '^D:')[0]
            if (!$sddl) { throw 'Cannot read the service permissions.' }
            $sd = [Security.AccessControl.RawSecurityDescriptor]::new($sddl)
            $ace = [Security.AccessControl.CommonAce]::new('None','AccessAllowed',0x34,$sid,$false,$null)
            $sd.DiscretionaryAcl.InsertAce($sd.DiscretionaryAcl.Count,$ace)
            Invoke-SC @('sdset',$name,$sd.GetSddlForm('All'))
        } catch { Remove-ServiceEntry -Confirm:$false; throw }
        return
    }
    if ($Action -eq 'Rollback') {
        if (!(Test-Path -LiteralPath $previous)) { throw 'No previous core is available.' }
        [IO.File]::Replace($previous,$core,"$core.displaced")
        [IO.File]::Delete("$core.displaced")
        return
    }
    if ($Tag -notmatch '^v\d+\.\d+\.\d+$') { throw 'Invalid stable release tag.' }
    if ($Action -eq 'Activate') {
        $candidate="$core.staged.exe"
        $version=& $candidate -v
        if ($LASTEXITCODE -or "$version" -notmatch ("^Mihomo(?: Meta)?\s+" + [regex]::Escape($Tag) + "\s")) { throw 'Staged core version mismatch.' }
        [IO.File]::Replace($candidate,$core,$previous)
        return
    }
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $isArm64 = ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') -or ($env:PROCESSOR_ARCHITEW6432 -eq 'ARM64')
    $assetName = if ($isArm64) { "mihomo-windows-arm64-$Tag.zip" } else { "mihomo-windows-amd64-v1-$Tag.zip" }
    $url = "https://github.com/MetaCubeX/mihomo/releases/download/$Tag/$assetName"
    try {
        $release = Invoke-RestMethod "https://api.github.com/repos/MetaCubeX/mihomo/releases/tags/$Tag"
        $asset = @($release.assets | Where-Object name -eq $assetName)
        if ($release.prerelease -or $release.draft -or $release.tag_name -ne $Tag -or $asset.Count -ne 1 -or $asset[0].browser_download_url -cne $url) { throw 'Invalid release metadata.' }
        $digest=$asset[0].digest
    } catch {
        # Windows PowerShell 5.1 throws WebException, so match on the status code instead of the type.
        $status = if ($_.Exception.Response) { [int]$_.Exception.Response.StatusCode } else { 0 }
        if ($status -notin @(403,429)) { throw }
        $page=(Invoke-WebRequest -UseBasicParsing "https://github.com/MetaCubeX/mihomo/releases/expanded_assets/$Tag").Content
        $pattern='aria-label="Copy to clipboard digest for '+[regex]::Escape($assetName)+'"[^>]*?value="(sha256:[a-f0-9]{64})"'
        $matched=[regex]::Matches($page,$pattern)
        if ($matched.Count -ne 1) { throw 'Invalid release metadata.' }
        $digest=$matched[0].Groups[1].Value
    }
    if ($digest -notmatch '^sha256:[0-9a-f]{64}$') { throw 'Invalid release metadata.' }
    $temp = Join-Path $PSScriptRoot ([Guid]::NewGuid().ToString())
    [IO.Directory]::CreateDirectory($temp) | Out-Null
    try {
        $zip = Join-Path $temp 'core.zip'
        (New-Object Net.WebClient).DownloadFile($url,$zip)
        if ("sha256:$((Get-FileHash $zip).Hash)" -ne $digest) { throw 'Core archive checksum mismatch.' }
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $archive = [IO.Compression.ZipFile]::OpenRead($zip)
        $candidate = Join-Path $temp 'mihomo.exe'
        try {
            if ($archive.Entries.Count -ne 1 -or $archive.Entries[0].Name -notlike '*.exe') { throw 'Unexpected core archive contents.' }
            [IO.Compression.ZipFileExtensions]::ExtractToFile($archive.Entries[0],$candidate)
        } finally { $archive.Dispose() }
        $version = & $candidate -v
        if ($LASTEXITCODE -or "$version" -notmatch ("^Mihomo(?: Meta)?\s+" + [regex]::Escape($Tag) + "\s")) { throw 'Core version mismatch.' }
        $candidateSha = (Get-FileHash $candidate -Algorithm SHA256).Hash.ToLowerInvariant()
        . (Join-Path $PSScriptRoot 'sign-policy.ps1')
        # Brand the downloaded core before signing. Windows reads the firewall entry's publisher
        # and icon from the file's version resources and upstream mihomo ships without any, so an
        # in-app core update used to leave the live install showing an unknown publisher.
        $brandEditor = Join-Path $PSScriptRoot 'rcedit-x64.exe'
        $brandIcon = Join-Path $PSScriptRoot 'app.ico'
        if ((Test-Path -LiteralPath $brandEditor) -and (Test-Path -LiteralPath $brandIcon)) {
            # The zip was digest-verified against GitHub release metadata above; pass the
            # candidate's hash so brand-core.ps1 records a provenance file tying the branded
            # binary back to the upstream release.
            & (Join-Path $PSScriptRoot 'brand-core.ps1') -Editor $brandEditor -Core $candidate -Icon $brandIcon -Product 'CFW Mihomo Core' -ExpectedUpstreamSha256 $candidateSha -UpstreamSource $url
        }
        if (Resolve-CfwSigningCert) {
            & (Join-Path $PSScriptRoot 'sign.ps1') -File $candidate -Description 'CFW Mihomo Core'
        }
        if (Test-Path -LiteralPath "$core.staged.exe") { [IO.File]::Delete("$core.staged.exe") }
        [IO.File]::Move($candidate,"$core.staged.exe")
    } finally { Remove-Item -LiteralPath $temp -Recurse -Force }
} catch {
    [IO.File]::WriteAllText((Join-Path $PSScriptRoot 'last-error.txt'),$_.Exception.Message)
    throw
} finally { $gate.ReleaseMutex(); $gate.Dispose() }

# SIG # Begin signature block
# MIInVAYJKoZIhvcNAQcCoIInRTCCJ0ECAQExDzANBglghkgBZQMEAgEFADB5Bgor
# BgEEAYI3AgEEoGswaTA0BgorBgEEAYI3AgEeMCYCAwEAAAQQH8w7YFlLCE63JNLG
# KX7zUQIBAAIBAAIBAAIBAAIBADAxMA0GCWCGSAFlAwQCAQUABCDHG1UaCw7HQkmD
# WEJC28E4D3Ej2N7NPgOt/+mI5feciqCCIAgwggXJMIIEsaADAgECAhAbtY8lKt8j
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
# BgkqhkiG9w0BCQQxIgQgqzL0E4nMVAmpn3eVg117AOxSIuHwG3xF56UZNzxfPp8w
# DQYJKoZIhvcNAQEBBQAEggGAjQ2GdKA3+Wl8ToFAI6sK/MEkiip/O8YGFn8QDP2k
# KH1TWnH9c+lSyNKxVKUvwm4xps0KTjffCB3r0hT7/RsugKCktQtaeVVQFs00nTPL
# 3pxZ7xZuiT/E/KBrCnmQK0e1BXazbmE5bGFfy4JIw3MAjFzT0J9uNlklC/xQ70Su
# DGxblvyKEm6t1gCLGzTloUItnWFnJuwPKddJflIjhUfCsXN6BbJ/aUv70bfBxHOG
# eMFbUZHUaqZqva5CW+jrqGDO1M0qKyknz8bDhC0gimS8ix0YYSKTNdnXpY0hw8aH
# PF+SBqTbaH8DKBwDcQ11Cgnuw5Y5XFLravmIBtIJKV3Fc+ZF7x8yFan0Ng6E9Q5Q
# vlt3a/gkwmluLbLpVut4jyi8ZKTJaCaPEBRgbLCZLUAPlwfU3UGsmx99FeUJlUjn
# R14GJrJ/d3VRCSrfqzh6vo9DkSKgRVQzQbs2+yEfPRtpYCUSNNRC7jrtrSml3xB2
# vyc0GmBzsyiDxPtnMqdGm0E5oYIEAjCCA/4GCSqGSIb3DQEJBjGCA+8wggPrAgEB
# MGowVjELMAkGA1UEBhMCUEwxITAfBgNVBAoTGEFzc2VjbyBEYXRhIFN5c3RlbXMg
# Uy5BLjEkMCIGA1UEAxMbQ2VydHVtIFRpbWVzdGFtcGluZyAyMDIxIENBAhAo8HfB
# HDa9/l90MkdwJy4DMA0GCWCGSAFlAwQCAgUAoIIBVjAaBgkqhkiG9w0BCQMxDQYL
# KoZIhvcNAQkQAQQwHAYJKoZIhvcNAQkFMQ8XDTI3MDEwMjA1NDYxNVowNwYLKoZI
# hvcNAQkQAi8xKDAmMCQwIgQghb6Q4QrSQ418ySi2r0iwmrIIF3zs+LASbFjTkQUl
# xDwwPwYJKoZIhvcNAQkEMTIEMO6n0pfeVNd8+642Tv+RcQmNichph5prz1tu2G9R
# ZGvyRjehb5yX8CkBTprK7IpvWzCBnwYLKoZIhvcNAQkQAgwxgY8wgYwwgYkwgYYE
# FFcUaEEMqFrzQk75FkpRNhD0042YMG4wWqRYMFYxCzAJBgNVBAYTAlBMMSEwHwYD
# VQQKExhBc3NlY28gRGF0YSBTeXN0ZW1zIFMuQS4xJDAiBgNVBAMTG0NlcnR1bSBU
# aW1lc3RhbXBpbmcgMjAyMSBDQQIQKPB3wRw2vf5fdDJHcCcuAzANBgkqhkiG9w0B
# AQEFAASCAgCMg6ULsogHBPNzHGlvrColoZZFl827yoiqza7Z9c2FpglrDSri/0tj
# V2PTD0CRidbv3hN1lhRsVIr6sl4Rf5ske6WIYNqit9+FHlxIvdMRw7c597pjvlFD
# cwIoLPkFeH5oRrn+nV+3+u6bB5h7CHvMayLGG4LfrVviNQ16jio/T5mzUrTUokkl
# 237EchrpK2U3blSCwShX88CPVQGBo8FWWvShon7IbUp/jPNXWtxUhzI9QO9KMGEw
# lG9W1tvBrPBs+WApNXupOZmInFsu3bR/6WyZ9BiS8jQdjFMRq9COkCVhgRIMUv7O
# fzKo1dcVy3no1PmxlosTv6aCURr2HuuE5PTluQ3BkSNcqNTXhutKSIiEnYrKSLKv
# vDEYH5QuV60AKnXzNE9zqeBeb/RSvgMuj3EjPPuMjvkXLJ7HLU457TDS7j7hYqIl
# u6dZEl49uSTNdfvO4nVrJ36wIZunG1kkziGZC5UMMGIX3iEZzYoWWhnOWMIb4VMu
# za+5tWbA5PNShEB5ZzFTdmG7eo1WMI4GZti08ZPvVIBxY+MMlQUDiUCDg5dWorAf
# EhtYPa1SNnoi1lsE9zgYcIBoQ/ty7tjERO17MFNU98xKMhUyNniFWyPGuF35Rj/f
# jbfGGJPnO9q85IZFcidGJpuIjsOJcLHODqPG1YKqKBCT9HW8ymf/3A==
# SIG # End signature block
