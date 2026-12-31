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
        $escaped = [Security.SecurityElement]::Escape($dir)
        $binary = [Security.SecurityElement]::Escape($core)
        $xml = "<service><id>$name</id><name>$edition</name><description>Mihomo proxy core</description><executable>$binary</executable><arguments>-d &quot;$escaped&quot;</arguments><workingdirectory>$escaped</workingdirectory><logpath>$escaped\logs</logpath><log mode=""roll""></log><stoptimeout>10 sec</stoptimeout></service>"
        if (Get-Service -Name $name -ErrorAction SilentlyContinue) {
            if ([IO.File]::ReadAllText($xmlPath) -ne $xml) { throw 'Uninstall the existing service before changing its profile directory.' }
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
        . (Join-Path $PSScriptRoot 'sign-policy.ps1')
        # Brand the downloaded core before signing. Windows reads the firewall entry's publisher
        # and icon from the file's version resources and upstream mihomo ships without any, so an
        # in-app core update used to leave the live install showing an unknown publisher.
        $brandEditor = Join-Path $PSScriptRoot 'rcedit-x64.exe'
        $brandIcon = Join-Path $PSScriptRoot 'app.ico'
        if ((Test-Path -LiteralPath $brandEditor) -and (Test-Path -LiteralPath $brandIcon)) {
            & (Join-Path $PSScriptRoot 'brand-core.ps1') -Editor $brandEditor -Core $candidate -Icon $brandIcon -Product 'CFW Mihomo Core'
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
