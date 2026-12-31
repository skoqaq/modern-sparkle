#Requires -Version 7.0
param([Parameter(Mandatory)][string]$Work,[Parameter(Mandatory)][string]$Output,[string]$ProfilesOutput,[string]$Installed=(Join-Path $env:ProgramFiles 'CFW Native'))
$ErrorActionPreference = 'Stop'
$bin = $Installed
$root = Join-Path $Work 'user'
$legacy = Join-Path $Work 'legacy'
if(Get-Service -Name CFWNativeMihomo -ErrorAction SilentlyContinue){throw 'A CFW Native service already exists on this host.'}
New-Item -ItemType Directory -Force $root,$legacy | Out-Null
$port=[Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,0)
$port.Start()
try {$mixed=$port.LocalEndpoint.Port} finally {$port.Stop()}
[IO.File]::WriteAllLines((Join-Path $root 'settings.yaml'),@("mixed-port: $mixed",'mode: rule','showNotifications: false'))
function Switch-TestMode([bool]$Enabled) {
    $requests = @(@{id=1;method='setting';args=@{key='language';value='zh-CN'}},
                  @{id=2;method='service-mode';args=@{value=$Enabled}},
                  @{id=3;method='service-status'},@{id=4;method='quit'})
    $replies = @($requests | ForEach-Object {ConvertTo-Json $_ -Compress} |
        & "$bin\native\cfw-bridge.exe" --home $root --legacy $legacy | ForEach-Object {ConvertFrom-Json $_})
    if($LASTEXITCODE -or $replies.Count -ne 4) {throw 'Incomplete bridge response'}
    foreach($reply in $replies) {if($reply.error){throw $reply.error}}
    if($replies[2].result -ne $Enabled){throw 'Service health check failed'}
}
try {
    Switch-TestMode $true
    & "$PSScriptRoot\windows-ui.ps1" -App "$bin\ModernSparkle-Native.exe" -Work $Work -Output $Output -ExpectService -ClickClose -ProfilesOutput $ProfilesOutput
} finally {
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        try {
            Switch-TestMode $false
            break
        } catch {
            if ($attempt -eq 3) { throw }
            Start-Sleep -Milliseconds 700
        }
    }
}

