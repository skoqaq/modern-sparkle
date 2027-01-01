#Requires -Version 7.0
# Isolated ClashElectron dev-tree smoke: CDP up + renderer target (no system install).
param(
    [int]$Port = 19222,
    [int]$WaitSeconds = 12
)

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$app = Join-Path $root 'ClashElectron\app'
Get-CimInstance Win32_Process -ErrorAction SilentlyContinue |
    Where-Object { $_.CommandLine -and $_.CommandLine -like '*cfw-probe-ud*' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
Start-Sleep -Milliseconds 400
$homeDir = Join-Path $env:TEMP "cfw-probe-home-$Port"
$ud = Join-Path $env:TEMP "cfw-probe-ud-$Port"
Remove-Item -Recurse -Force $homeDir, $ud -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force -Path (Join-Path $homeDir 'profiles') | Out-Null

$env:ELECTRON_MIRROR = 'https://npmmirror.com/mirrors/electron/'
$env:CFW_CLASH_HOME = $homeDir

function Get-InternetSettingsSnap {
    $p = Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' -ErrorAction SilentlyContinue
    if (-not $p) { return [ordered]@{} }
    [ordered]@{
        ProxyEnable    = $p.ProxyEnable
        ProxyServer    = $p.ProxyServer
        ProxyOverride  = $p.ProxyOverride
        AutoConfigURL  = $p.AutoConfigURL
    }
}

$regBefore = Get-InternetSettingsSnap

function Send-Cdp {
    param(
        [System.Net.WebSockets.ClientWebSocket]$Ws,
        [System.Threading.CancellationToken]$Token,
        [int]$Id,
        [string]$Method,
        [hashtable]$Params = @{}
    )
    $payload = @{ id = $Id; method = $Method }
    if ($Params.Count -gt 0) { $payload.params = $Params }
    $json = $payload | ConvertTo-Json -Compress -Depth 6
    $bytes = [Text.Encoding]::UTF8.GetBytes($json)
    $seg = [ArraySegment[byte]]::new($bytes)
    $null = $Ws.SendAsync($seg, [Net.WebSockets.WebSocketMessageType]::Text, $true, $Token).GetAwaiter().GetResult()
}

function Receive-CdpById {
    param(
        [System.Net.WebSockets.ClientWebSocket]$Ws,
        [System.Threading.CancellationToken]$Token,
        [int]$Id
    )
    $buf = [byte[]]::new(65536)
    while ($true) {
        $seg = [ArraySegment[byte]]::new($buf)
        $result = $Ws.ReceiveAsync($seg, $Token).GetAwaiter().GetResult()
        $text = [Text.Encoding]::UTF8.GetString($buf, 0, $result.Count)
        $obj = $text | ConvertFrom-Json
        if ($obj.id -eq $Id) { return $obj }
    }
}

function Invoke-CdpEvaluate {
    param([string]$WsUrl, [string]$Expression, [int]$WaitMs = 15000)
    $ws = [System.Net.WebSockets.ClientWebSocket]::new()
    $cts = [Threading.CancellationTokenSource]::new()
    $cts.CancelAfter($WaitMs)
    $token = $cts.Token
    $ws.ConnectAsync([Uri]$WsUrl, $token).GetAwaiter().GetResult()
    try {
        Send-Cdp -Ws $ws -Token $token -Id 1 -Method 'Runtime.enable'
        $null = Receive-CdpById -Ws $ws -Token $token -Id 1
        Send-Cdp -Ws $ws -Token $token -Id 2 -Method 'Runtime.evaluate' -Params @{
            expression   = $Expression
            awaitPromise = $true
            returnByValue = $true
        }
        return Receive-CdpById -Ws $ws -Token $token -Id 2
    }
    finally {
        try { $ws.Dispose() } catch {}
    }
}

$proc = Start-Process -FilePath 'npx' -ArgumentList @(
    '-y', 'electron@45.8.3', $app,
    "--home=$homeDir",
    "--user-data-dir=$ud",
    "--remote-debugging-port=$Port",
    '--random-port'
) -WorkingDirectory $app -PassThru

try {
    $version = $null
    $deadline = (Get-Date).AddSeconds($WaitSeconds)
    while ((Get-Date) -lt $deadline) {
        try {
            $version = Invoke-RestMethod -Uri "http://127.0.0.1:$Port/json/version" -TimeoutSec 2
            break
        }
        catch {
            Start-Sleep -Milliseconds 500
        }
    }
    if (-not $version) {
        throw "CDP did not listen on port $Port within ${WaitSeconds}s"
    }
    $list = Invoke-RestMethod -Uri "http://127.0.0.1:$Port/json/list" -TimeoutSec 5
    $page = $list | Where-Object { $_.type -eq 'page' } | Select-Object -First 1
    $trayLocal = Test-Path (Join-Path $app 'assets\cfw-tray-local\tray\win\tray_normal.ico')
    $trayStatus = $null
    $proxySmoke = $null
    if ($page.webSocketDebuggerUrl) {
        Start-Sleep -Seconds 6
        $eval = Invoke-CdpEvaluate -WsUrl $page.webSocketDebuggerUrl -Expression @'
(async () => {
  const api = globalThis.cfw || (typeof window !== 'undefined' ? window.cfw : null);
  if (!api) return { error: 'preload missing' };
  let tray = api.getTrayStatus ? await api.getTrayStatus() : null;
  for (let i = 0; i < 20; i++) {
    if (tray && tray.created && tray.toolTip) break;
    await new Promise((r) => setTimeout(r, 400));
    tray = api.getTrayStatus ? await api.getTrayStatus() : null;
  }
  const snap = api.getSnapshot ? await api.getSnapshot() : null;
  const ctrl = api.getControllerInfo ? await api.getControllerInfo() : null;
  let version = null;
  let ipcBlocked = null;
  let proxies = null;
  try {
    proxies = await api.mihomoRequest('GET', '/proxies');
  } catch (e) {
    proxies = { error: String(e) };
  }
  try {
    await api.mihomoRequest('PATCH', '/configs', { mode: 'rule' });
    ipcBlocked = false;
  } catch {
    ipcBlocked = true;
  }
  const proxyNames = proxies && proxies.proxies ? Object.keys(proxies.proxies).slice(0, 5) : null;
  return JSON.stringify({
    tray: tray ? {
      keys: Object.keys(tray),
      created: !!tray.created,
      iconEmpty: !!tray.iconEmpty,
      iconPath: String(tray.iconPath || ''),
      toolTip: String(tray.toolTip || ''),
      leftClick: String(tray.leftClick || ''),
      doubleClick: String(tray.doubleClick || ''),
    } : null,
    connected: snap?.connected ?? null,
    isolatedHome: snap?.isIsolatedHome ?? null,
    mode: snap?.mode ?? null,
    serviceState: snap?.serviceState ?? null,
    port: snap?.port ?? null,
    systemProxy: snap?.systemProxy ?? null,
    controllerPort: ctrl?.port ?? null,
    proxySample: proxyNames,
    ipcBlocked,
  });
})()
'@ -WaitMs 25000
        if ($eval.result -and $eval.result.result) {
            $raw = $eval.result.result.value
            if ($raw -is [string]) {
                $proxySmoke = $raw | ConvertFrom-Json
            }
            else {
                $proxySmoke = $raw
            }
            $trayStatus = $proxySmoke.tray
        }
        if (-not $proxySmoke) {
            throw 'proxySmoke missing (CDP Runtime.evaluate)'
        }
        if ($proxySmoke.isolatedHome -ne $true) {
            throw 'probe expected isolatedHome=true'
        }
        if ($proxySmoke.connected -ne $true) {
            throw 'mihomo not connected in isolated probe'
        }
        if ($proxySmoke.systemProxy -eq $true) {
            throw 'systemProxy must stay false in isolated probe'
        }
        if ($proxySmoke.ipcBlocked -ne $true) {
            throw 'renderer must not reach PATCH /configs (IPC allowlist)'
        }
        if (-not $proxySmoke.proxySample) {
            throw 'GET /proxies returned no proxySample keys'
        }
        if ($proxySmoke.mode -ne 'local') {
            throw "isolated probe expected mode=local, got $($proxySmoke.mode)"
        }
        if ($proxySmoke.serviceState -eq 'running') {
            throw 'isolated probe must not attach to a running CFW service'
        }
        if ($trayStatus.toolTip -ne 'Clash for Windows') {
            throw "tray tooltip expected CFW string, got $(ConvertTo-Json $trayStatus -Compress)"
        }
        if ($trayStatus.leftClick -ne 'toggle') {
            throw "tray leftClick overlay expected toggle, got $($trayStatus.leftClick)"
        }
        if ($trayStatus.doubleClick -ne 'show') {
            throw "tray doubleClick overlay expected show, got $($trayStatus.doubleClick)"
        }
    }
    $uiaHits = @()
    try {
        Add-Type -AssemblyName UIAutomationClient -ErrorAction Stop
        Add-Type -AssemblyName UIAutomationTypes -ErrorAction Stop
        $rootEl = [System.Windows.Automation.AutomationElement]::RootElement
        $nameCond = New-Object System.Windows.Automation.PropertyCondition(
            [System.Windows.Automation.AutomationElement]::NameProperty,
            'Clash for Windows'
        )
        $trayWnd = $rootEl.FindFirst(
            [System.Windows.Automation.TreeScope]::Children,
            (New-Object System.Windows.Automation.PropertyCondition(
                [System.Windows.Automation.AutomationElement]::ClassNameProperty,
                'Shell_TrayWnd'
            ))
        )
        $scopes = @()
        if ($trayWnd) { $scopes += $trayWnd }
        $overflow = $rootEl.FindFirst(
            [System.Windows.Automation.TreeScope]::Children,
            (New-Object System.Windows.Automation.PropertyCondition(
                [System.Windows.Automation.AutomationElement]::ClassNameProperty,
                'NotifyIconOverflowWindow'
            ))
        )
        if ($overflow) { $scopes += $overflow }
        if ($scopes.Count -eq 0) { $scopes = @($rootEl) }
        foreach ($scope in $scopes) {
            $all = $scope.FindAll([System.Windows.Automation.TreeScope]::Descendants, $nameCond)
            for ($i = 0; $i -lt $all.Count; $i++) {
                $el = $all.Item($i)
                $uiaHits += [PSCustomObject]@{
                    name      = $el.Current.Name
                    className = $el.Current.ClassName
                    control   = $el.Current.ControlType.ProgrammaticName
                }
            }
        }
    }
    catch {
        $uiaHits = @([PSCustomObject]@{ error = $_.Exception.Message })
    }

    [PSCustomObject]@{
        cdpUserAgent  = $version.'User-Agent'
        pageTargets   = @($list | Where-Object { $_.type -eq 'page' }).Count
        rendererUrl   = $page.url
        clashHome     = $homeDir
        trayLocalIco  = $trayLocal
        trayStatus    = if ($trayStatus) { $trayStatus | ConvertTo-Json -Compress } else { $null }
        trayUiaHits   = ($uiaHits | ConvertTo-Json -Compress -Depth 4)
        trayUiaCount  = @($uiaHits | Where-Object { $_.name -eq 'Clash for Windows' }).Count
        proxySmoke    = if ($proxySmoke) { $proxySmoke | ConvertTo-Json -Compress -Depth 6 } else { $null }
        hkcuBefore    = ($regBefore | ConvertTo-Json -Compress)
        hkcuAfter     = (Get-InternetSettingsSnap | ConvertTo-Json -Compress)
        hkcuUnchanged = ($regBefore | ConvertTo-Json -Compress) -eq (Get-InternetSettingsSnap | ConvertTo-Json -Compress)
    } | Format-List
    $regAfter = Get-InternetSettingsSnap
    if (($regBefore | ConvertTo-Json -Compress) -ne ($regAfter | ConvertTo-Json -Compress)) {
        throw 'HKCU Internet Settings changed during isolated probe'
    }
}
finally {
    if ($proc -and -not $proc.HasExited) {
        Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
    }
    Get-CimInstance Win32_Process -ErrorAction SilentlyContinue |
        Where-Object { $_.ParentProcessId -eq $proc.Id -or $_.ProcessId -eq $proc.Id } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
}