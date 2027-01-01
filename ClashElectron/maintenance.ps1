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
