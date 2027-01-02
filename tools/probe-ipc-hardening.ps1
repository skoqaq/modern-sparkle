#Requires -Version 7.0
# Real-Electron runtime probe for the P1 IPC hardening work.
# Launches the built app in an isolated home + temp user-data-dir with CDP,
# then asserts:
#   (a) an IPC call from the trusted main frame succeeds,
#   (b) an IPC call from a foreign-origin window (same preload, about:blank,
#       created via the app's --ipc-selftest hook) is rejected and logged as
#       IPC_REJECTED in logs/app.log,
#   (c) the production main-frame response carries the header CSP,
#   (d) the meta CSP contains no localhost exception.
# Run:  pwsh -File tools/probe-ipc-hardening.ps1 [-Port 19223]
param(
    [int]$Port = 19223,
    [int]$WaitSeconds = 20
)

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$app = Join-Path $root 'ClashElectron\app'

foreach ($required in @('dist\renderer\index.html', 'dist\main\index.cjs', 'dist\preload\index.cjs')) {
    if (-not (Test-Path (Join-Path $app $required))) {
        throw "missing build output: $required (run 'npm run build' in ClashElectron/app first)"
    }
}

# Kill leftovers from a previous probe run, then prepare isolated dirs.
Get-CimInstance Win32_Process -ErrorAction SilentlyContinue |
    Where-Object { $_.CommandLine -and $_.CommandLine -like '*cfw-ipc-probe-ud*' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
Start-Sleep -Milliseconds 400

$homeDir = Join-Path $env:TEMP "cfw-ipc-probe-home-$Port"
$ud = Join-Path $env:TEMP "cfw-ipc-probe-ud-$Port"
Remove-Item -Recurse -Force $homeDir, $ud -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force -Path (Join-Path $homeDir 'profiles') | Out-Null
$env:CFW_CLASH_HOME = $homeDir
# The probe must launch a real Electron runtime, not a Node process.
Remove-Item Env:\ELECTRON_RUN_AS_NODE -ErrorAction SilentlyContinue

function Send-Cdp {
    param($Ws, $Token, [int]$Id, [string]$Method, [hashtable]$Params = @{})
    $payload = @{ id = $Id; method = $Method }
    if ($Params.Count -gt 0) { $payload.params = $Params }
    $bytes = [Text.Encoding]::UTF8.GetBytes(($payload | ConvertTo-Json -Compress -Depth 8))
    $null = $Ws.SendAsync([ArraySegment[byte]]::new($bytes), [Net.WebSockets.WebSocketMessageType]::Text, $true, $Token).GetAwaiter().GetResult()
}

function Receive-CdpMessage {
    param($Ws, $Token)
    $buf = [byte[]]::new(1048576)
    $sb = [Text.StringBuilder]::new()
    while ($true) {
        $seg = [ArraySegment[byte]]::new($buf)
        $result = $Ws.ReceiveAsync($seg, $Token).GetAwaiter().GetResult()
        [void]$sb.Append([Text.Encoding]::UTF8.GetString($buf, 0, $result.Count))
        if ($result.EndOfMessage) { break }
    }
    return $sb.ToString()
}

function Receive-CdpById {
    param($Ws, $Token, [int]$Id)
    while ($true) {
        $obj = Receive-CdpMessage -Ws $Ws -Token $Token | ConvertFrom-Json
        if ($obj.id -eq $Id) { return ,$obj }
    }
}

function Receive-CdpEvent {
    # Collect events until one matches $Method (or timeout), buffering matches.
    param($Ws, [string]$Method, [int]$TimeoutMs = 8000)
    $cts = [Threading.CancellationTokenSource]::new()
    $cts.CancelAfter($TimeoutMs)
    try {
        while ($true) {
            $text = Receive-CdpMessage -Ws $Ws -Token $cts.Token
            $obj = $text | ConvertFrom-Json
            if ($obj.PSObject.Properties.Name -contains 'method' -and $obj.method -eq $Method) {
                return ,$obj
            }
        }
    }
    catch {
        return $null
    }
}

function Invoke-CdpEval {
    param([string]$WsUrl, [string]$Expression, [int]$WaitMs = 20000)
    $ws = [System.Net.WebSockets.ClientWebSocket]::new()
    $cts = [Threading.CancellationTokenSource]::new()
    $cts.CancelAfter($WaitMs)
    $token = $cts.Token
    $null = $ws.ConnectAsync([Uri]$WsUrl, $token).GetAwaiter().GetResult()
    try {
        $null = Send-Cdp -Ws $ws -Token $token -Id 1 -Method 'Runtime.enable'
        $null = Receive-CdpById -Ws $ws -Token $token -Id 1
        $null = Send-Cdp -Ws $ws -Token $token -Id 2 -Method 'Runtime.evaluate' -Params @{
            expression     = $Expression
            awaitPromise   = $true
            returnByValue  = $true
            throwOnSideEffect = $false
        }
        return Receive-CdpById -Ws $ws -Token $token -Id 2
    }
    finally { try { $ws.Dispose() } catch { Write-Verbose "WebSocket dispose failed: $_" } }
}

$electronArgs = @(
    '-y', 'electron@45.8.3', $app,
    "--home=$homeDir",
    "--user-data-dir=$ud",
    "--remote-debugging-port=$Port",
    '--random-port',
    '--ipc-selftest'
)
$proc = Start-Process -FilePath 'npx' -ArgumentList $electronArgs -WorkingDirectory $app -PassThru

try {
    $version = $null
    $deadline = (Get-Date).AddSeconds($WaitSeconds)
    while ((Get-Date) -lt $deadline) {
        try {
            $version = Invoke-RestMethod -Uri "http://127.0.0.1:$Port/json/version" -TimeoutSec 2
            break
        }
        catch { Start-Sleep -Milliseconds 500 }
    }
    if (-not $version) { throw "CDP did not listen on port $Port within ${WaitSeconds}s" }

    $list = Invoke-RestMethod -Uri "http://127.0.0.1:$Port/json/list" -TimeoutSec 5
    $mainTarget = $list | Where-Object { $_.type -eq 'page' -and $_.url -like '*renderer/index.html*' } | Select-Object -First 1
    $foreignTarget = $list | Where-Object { $_.type -eq 'page' -and $_.url -eq 'about:blank' } | Select-Object -First 1
    if (-not $mainTarget) { throw 'main renderer target not found via CDP' }
    if (-not $foreignTarget) { throw 'foreign about:blank target (--ipc-selftest) not found via CDP' }

    # (c) header CSP: inspect the main-frame document response headers.
    $ws = [System.Net.WebSockets.ClientWebSocket]::new()
    $cts = [Threading.CancellationTokenSource]::new(); $cts.CancelAfter(30000); $token = $cts.Token
    $null = $ws.ConnectAsync([Uri]$mainTarget.webSocketDebuggerUrl, $token).GetAwaiter().GetResult()
    $headerCsp = $null
    try {
        $null = Send-Cdp -Ws $ws -Token $token -Id 10 -Method 'Network.enable'
        $null = Receive-CdpById -Ws $ws -Token $token -Id 10
        $null = Send-Cdp -Ws $ws -Token $token -Id 11 -Method 'Page.enable'
        $null = Receive-CdpById -Ws $ws -Token $token -Id 11
        $null = Send-Cdp -Ws $ws -Token $token -Id 12 -Method 'Page.reload' -Params @{ ignoreCache = $true }
        $null = Receive-CdpById -Ws $ws -Token $token -Id 12
        $deadline2 = (Get-Date).AddSeconds(15)
        $seenMethods = New-Object System.Collections.Generic.List[string]
        $cts2 = [Threading.CancellationTokenSource]::new(); $cts2.CancelAfter(16000)
        try {
            while ((Get-Date) -lt $deadline2 -and -not $headerCsp) {
                $text = Receive-CdpMessage -Ws $ws -Token $cts2.Token
                $obj = $text | ConvertFrom-Json
                if ($obj.PSObject.Properties.Name -contains 'method') {
                    if ($seenMethods.Count -lt 40) { [void]$seenMethods.Add([string]$obj.method) }
                }
                if ($obj.method -in @('Network.responseReceivedExtraInfo', 'Network.responseReceived')) {
                    $u = [string]$(if ($obj.params.url) { $obj.params.url } elseif ($obj.params.response) { $obj.params.response.url } else { '' })
                    if ($u -like '*renderer/index.html*' -or $u -like 'file://*index.html') {
                        $hdrs = if ($obj.params.headers) { $obj.params.headers } elseif ($obj.params.response) { $obj.params.response.headers } else { $null }
                        if ($hdrs) {
                            $cspKey = ($hdrs.PSObject.Properties.Name | Where-Object { $_ -ieq 'content-security-policy' } | Select-Object -First 1)
                            if ($cspKey) { $headerCsp = [string]$hdrs.$cspKey }
                        }
                    }
                }
            }
        }
        catch {
            # timed out collecting events; proceed with what we have
            Write-Verbose "CSP event collection ended: $_"
        }
    }
    finally { try { $ws.Dispose() } catch { Write-Verbose "WebSocket dispose failed: $_" } }
    if (-not $headerCsp) { Write-Host "debug network methods: $($seenMethods -join ',')" }

    # (a) main frame IPC succeeds; (d) meta CSP has no localhost.
    $mainEval = Invoke-CdpEval -WsUrl $mainTarget.webSocketDebuggerUrl -WaitMs 30000 -Expression @'
(async () => {
  const api = globalThis.cfw || (typeof window !== 'undefined' ? window.cfw : null);
  if (!api) return JSON.stringify({ error: 'preload missing' });
  const snap = await api.getSnapshot();
  const meta = document.querySelector('meta[http-equiv="Content-Security-Policy"]');
  return JSON.stringify({
    mainFrameIpcOk: !!snap && typeof snap.port !== 'undefined' && typeof snap.edition !== 'undefined',
    cfwCapNamespaces: window.cfwCap ? Object.keys(window.cfwCap).sort().join(',') : null,
    metaCsp: meta ? meta.content : null,
  });
})()
'@
    $mainResp = @($mainEval) | Where-Object { $_.id -eq 2 } | Select-Object -First 1
    if (-not $mainResp) { throw "main frame evaluate produced no id=2 response: $($mainEval | ConvertTo-Json -Compress -Depth 6)" }
    if (-not ($mainResp.result.result.value -is [string])) { throw "main frame evaluate returned no value: $($mainResp | ConvertTo-Json -Compress -Depth 6)" }
    $main = ($mainResp.result.result.value -as [string]) | ConvertFrom-Json

    # (b) foreign window IPC is rejected.
    $foreignEval = Invoke-CdpEval -WsUrl $foreignTarget.webSocketDebuggerUrl -WaitMs 30000 -Expression @'
(async () => {
  const api = globalThis.cfw || (typeof window !== 'undefined' ? window.cfw : null);
  if (!api) return JSON.stringify({ error: 'preload missing' });
  try {
    const snap = await api.getSnapshot();
    return JSON.stringify({ rejected: false, hasSnapshot: !!snap });
  } catch (e) {
    return JSON.stringify({ rejected: true, error: String(e).slice(0, 200) });
  }
})()
'@
    if (-not $foreignEval.result) { throw "foreign evaluate failed: $($foreignEval | ConvertTo-Json -Compress -Depth 5)" }
    $foreignResp = @($foreignEval) | Where-Object { $_.id -eq 2 } | Select-Object -First 1
    if (-not ($foreignResp.result.result.value -is [string])) { throw "foreign evaluate returned no value: $($foreignResp | ConvertTo-Json -Compress -Depth 6)" }
    $foreign = ($foreignResp.result.result.value -as [string]) | ConvertFrom-Json

    Start-Sleep -Seconds 1
    $logPath = Join-Path $homeDir 'logs\app.log'
    $appLog = if (Test-Path $logPath) { Get-Content $logPath -Raw } else { '' }
    $rejectedLogged = $appLog -match 'IPC_REJECTED channel=cfw:get-snapshot'

    $results = [PSCustomObject]@{
        mainFrameIpcOk      = $main.mainFrameIpcOk
        cfwCapNamespaces    = $main.cfwCapNamespaces
        headerCspPresent    = [bool]$headerCsp
        headerCsp           = if ($headerCsp) { $headerCsp.Substring(0, [Math]::Min(160, $headerCsp.Length)) } else { $null }
        metaCspNoLocalhost  = ($main.metaCsp -and ($main.metaCsp -notmatch 'localhost'))
        metaCsp             = $main.metaCsp
        foreignIpcRejected  = $foreign.rejected
        foreignIpcError     = $foreign.error
        rejectedLogged      = $rejectedLogged
    }

    # Assertions
    if ($results.mainFrameIpcOk -ne $true) { throw 'main-frame IPC call did not succeed' }
    if ($results.cfwCapNamespaces -ne 'privileged,profile,readonly') { throw "cfwCap namespaces wrong: $($results.cfwCapNamespaces)" }
    if ($results.headerCspPresent -ne $true) { throw 'production header CSP missing on main-frame response' }
    if ($results.metaCspNoLocalhost -ne $true) { throw "meta CSP still contains a localhost exception: $($main.metaCsp)" }
    if ($results.foreignIpcRejected -ne $true) { throw "foreign window IPC was NOT rejected: $($foreign | ConvertTo-Json -Compress)" }
    if ($results.rejectedLogged -ne $true) { throw 'IPC_REJECTED not found in logs/app.log' }

    Write-Host 'PASS: all runtime IPC-hardening assertions satisfied' -ForegroundColor Green
    $results | Format-List
    exit 0
}
finally {
    if ($proc -and -not $proc.HasExited) {
        Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
    }
    Get-CimInstance Win32_Process -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -like '*cfw-ipc-probe-ud*' } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
}

