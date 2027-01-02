#Requires -Version 7.0
# Isolated ClashElectron dev-tree smoke: CDP up + renderer target (no system install).
param(
    [int]$Port = 19222,
    [int]$WaitSeconds = 12,
    [switch]$RelaxTrayShellCheck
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
        try { $ws.Dispose() } catch { Write-Verbose "WebSocket dispose failed: $_" }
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
    $trayHwndInfo = @()
    try {
        if (-not ('CfwTrayHwnd' -as [type])) {
            Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
public static class CfwTrayHwnd {
  public delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);
  [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc cb, IntPtr l);
  [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr h, EnumProc cb, IntPtr l);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern IntPtr FindWindow(string c, string t);
  [DllImport("user32.dll")] static extern bool PostMessage(IntPtr hWnd, uint msg, IntPtr w, IntPtr l);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr hWnd);
  [DllImport("user32.dll")] static extern bool IsIconic(IntPtr hWnd);
  const uint WM_LBUTTONDOWN = 0x0201;
  const uint WM_LBUTTONUP = 0x0202;
  const uint WM_LBUTTONDBLCLK = 0x0203;
  public static bool IsVisible(IntPtr h) { return IsWindowVisible(h); }
  public static bool IsMinimized(IntPtr h) { return IsIconic(h); }
  public static void PostDblClick(IntPtr h) {
    PostMessage(h, WM_LBUTTONDOWN, (IntPtr)1, IntPtr.Zero);
    PostMessage(h, WM_LBUTTONUP, IntPtr.Zero, IntPtr.Zero);
    PostMessage(h, WM_LBUTTONDBLCLK, (IntPtr)1, IntPtr.Zero);
    PostMessage(h, WM_LBUTTONUP, IntPtr.Zero, IntPtr.Zero);
  }
  public static uint TryTrayCallbackDblClick(IntPtr host, IntPtr dash) {
    uint[] msgs = { 0x0400, 0x0401, 0x0402, 0x8000, 0x8001, 0x8002 };
    foreach (var m in msgs) {
      PostMessage(host, m, IntPtr.Zero, (IntPtr)WM_LBUTTONDBLCLK);
      System.Threading.Thread.Sleep(250);
      if (dash != IntPtr.Zero && !IsIconic(dash)) return m;
    }
    return 0;
  }
  public static IntPtr FindOverflow() {
    var a = FindWindow("NotifyIconOverflowWindow", null);
    if (a != IntPtr.Zero) return a;
    return FindWindow("TopLevelWindowForOverflowXamlIsland", null);
  }
  public static List<string> List(uint[] pids) {
    var set = new HashSet<uint>(pids);
    var rows = new List<string>();
    EnumProc cb = (h, _) => {
      uint pid;
      GetWindowThreadProcessId(h, out pid);
      if (!set.Contains(pid)) return true;
      var cls = new StringBuilder(256);
      var txt = new StringBuilder(256);
      GetClassName(h, cls, 256);
      GetWindowText(h, txt, 256);
      rows.Add(pid + "|" + h.ToInt64().ToString("x") + "|" + cls + "|" + txt);
      EnumChildWindows(h, (ch, __) => {
        var c2 = new StringBuilder(256);
        var t2 = new StringBuilder(256);
        GetClassName(ch, c2, 256);
        GetWindowText(ch, t2, 256);
        rows.Add(pid + "|" + ch.ToInt64().ToString("x") + "|" + c2 + "|" + t2);
        return true;
      }, IntPtr.Zero);
      return true;
    };
    EnumWindows(cb, IntPtr.Zero);
    return rows;
  }
}
'@
        }
        Add-Type -AssemblyName UIAutomationClient -ErrorAction Stop
        Add-Type -AssemblyName UIAutomationTypes -ErrorAction Stop
        $marker = "cfw-probe-ud-$Port"
        $pids = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue |
            Where-Object { $_.CommandLine -and $_.CommandLine -like "*$marker*" } |
            ForEach-Object { $_.ProcessId })
        if ($pids.Count -eq 0) { $pids = @($proc.Id) }
        $trayHwndInfo = [CfwTrayHwnd]::List([uint32[]]$pids)
        $overflowHwnd = [CfwTrayHwnd]::FindOverflow()
        $rootEl = [System.Windows.Automation.AutomationElement]::RootElement
        $nameCond = New-Object System.Windows.Automation.PropertyCondition(
            [System.Windows.Automation.AutomationElement]::NameProperty,
            'Clash for Windows'
        )
        $helpCond = New-Object System.Windows.Automation.PropertyCondition(
            [System.Windows.Automation.AutomationElement]::HelpTextProperty,
            'Clash for Windows'
        )
        $matchCond = New-Object System.Windows.Automation.OrCondition($nameCond, $helpCond)
        $scopes = New-Object System.Collections.Generic.List[object]
        $trayWnd = $rootEl.FindFirst(
            [System.Windows.Automation.TreeScope]::Children,
            (New-Object System.Windows.Automation.PropertyCondition(
                [System.Windows.Automation.AutomationElement]::ClassNameProperty,
                'Shell_TrayWnd'
            ))
        )
        if ($trayWnd) { [void]$scopes.Add($trayWnd) }
        if ($overflowHwnd -ne [IntPtr]::Zero) {
            $fromOverflow = [System.Windows.Automation.AutomationElement]::FromHandle($overflowHwnd)
            if ($fromOverflow) { [void]$scopes.Add($fromOverflow) }
        }
        [void]$scopes.Add($rootEl)
        $seen = @{}
        foreach ($scope in $scopes) {
            $all = $scope.FindAll([System.Windows.Automation.TreeScope]::Descendants, $matchCond)
            for ($i = 0; $i -lt $all.Count; $i++) {
                $el = $all.Item($i)
                $key = '{0}|{1}|{2}' -f $el.Current.Name, $el.Current.ClassName, $el.Current.NativeWindowHandle
                if ($seen.ContainsKey($key)) { continue }
                $seen[$key] = $true
                $uiaHits += [PSCustomObject]@{
                    name      = $el.Current.Name
                    helpText  = $el.Current.HelpText
                    className = $el.Current.ClassName
                    control   = $el.Current.ControlType.ProgrammaticName
                }
            }
        }
    }
    catch {
        $uiaHits = @([PSCustomObject]@{ error = $_.Exception.Message })
    }
    $trayNotifyHost = [bool](($trayHwndInfo | Out-String) -match 'Electron_NotifyIconHostWindow')
    if (-not $trayNotifyHost -and -not $RelaxTrayShellCheck) {
        throw 'Electron_NotifyIconHostWindow missing (tray not registered with the shell)'
    }
    $dashHwnd = [IntPtr]::Zero
    $notifyHwnd = [IntPtr]::Zero
    foreach ($row in @($trayHwndInfo)) {
        $parts = [string]$row -split '\|', 4
        if ($parts.Count -lt 3) { continue }
        $h = [IntPtr][int64]("0x$($parts[1])")
        if ($parts[2] -eq 'Electron_NotifyIconHostWindow') { $notifyHwnd = $h }
        if ($parts[2] -eq 'Chrome_WidgetWin_1' -and $parts[3] -like 'CFW Mihomo*') { $dashHwnd = $h }
    }
    if ($page.webSocketDebuggerUrl) {
        $null = Invoke-CdpEvaluate -WsUrl $page.webSocketDebuggerUrl -Expression @'
(async () => {
  const api = globalThis.cfw;
  if (api && api.windowControl) await api.windowControl('minimize');
  return true;
})()
'@ -WaitMs 8000
        Start-Sleep -Milliseconds 400
    }
    $visibleAfterMin = if ($dashHwnd -ne [IntPtr]::Zero) { [CfwTrayHwnd]::IsVisible($dashHwnd) } else { $null }
    $minAfterMin = if ($dashHwnd -ne [IntPtr]::Zero) { [CfwTrayHwnd]::IsMinimized($dashHwnd) } else { $null }
    $trayCallbackMsg = 0
    if ($notifyHwnd -ne [IntPtr]::Zero) {
        [CfwTrayHwnd]::PostDblClick($notifyHwnd)
        Start-Sleep -Milliseconds 400
        if ($dashHwnd -ne [IntPtr]::Zero -and [CfwTrayHwnd]::IsMinimized($dashHwnd)) {
            $trayCallbackMsg = [CfwTrayHwnd]::TryTrayCallbackDblClick($notifyHwnd, $dashHwnd)
        }
    }
    $visibleAfterDbl = if ($dashHwnd -ne [IntPtr]::Zero) { [CfwTrayHwnd]::IsVisible($dashHwnd) } else { $null }
    $minAfterDbl = if ($dashHwnd -ne [IntPtr]::Zero) { [CfwTrayHwnd]::IsMinimized($dashHwnd) } else { $null }

    [PSCustomObject]@{
        cdpUserAgent  = $version.'User-Agent'
        pageTargets   = @($list | Where-Object { $_.type -eq 'page' }).Count
        rendererUrl   = $page.url
        clashHome     = $homeDir
        trayLocalIco  = $trayLocal
        trayStatus    = if ($trayStatus) { $trayStatus | ConvertTo-Json -Compress } else { $null }
        trayUiaHits   = ($uiaHits | ConvertTo-Json -Compress -Depth 4)
        trayUiaCount  = @($uiaHits | Where-Object {
            $_.name -eq 'Clash for Windows' -or $_.helpText -eq 'Clash for Windows'
        }).Count
        trayHwndInfo  = ($trayHwndInfo | Select-Object -First 40) -join '; '
        trayNotifyHost = $trayNotifyHost
        dashVisibleAfterMin = $visibleAfterMin
        dashMinAfterMin = $minAfterMin
        dashVisibleAfterDbl = $visibleAfterDbl
        dashMinAfterDbl = $minAfterDbl
        trayCallbackMsg = $trayCallbackMsg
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