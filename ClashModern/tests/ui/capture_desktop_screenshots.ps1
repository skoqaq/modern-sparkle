#Requires -Version 7.0
<#
.SYNOPSIS
    Launches ClashModern desktop in strict isolation, verifies window size clamp (>=850x603),
    navigates all 7+1 views (General, Proxies, Profiles, Logs, Connections, Rules, Settings, Core)
    at 850x603 & 1280x800 in Light & Dark themes, and saves PNG screenshots for the
    independent V-UI-AUDIT review.

.DESCRIPTION
    Scenarios:
      populated - demo profiles + real staged mihomo (normal connected UI), 850x603 + 1280x800
      error     - CFW_CORE points at a nonexistent binary so the core cannot start
                  (disconnected banner / boot error state), 850x603
      empty     - fresh home with no profile catalog (actionable empty states), 850x603

    Rail navigation uses the exact item geometry from app/lib/main.dart _DesktopRail:
    titlebar 28px + rates block (12+38+10+1+6) + 34px items -> item centers at 112+34*i.
    Every launch uses a UNIQUE temp --home and dynamic mixed ports; nothing outside
    modern/dist/screenshots and the temp dir is written.

.EXAMPLE
    pwsh -File tests/ui/capture_desktop_screenshots.ps1
#>
[CmdletBinding()]
param(
    [string]$App = '',
    [string]$Output = (Join-Path (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path 'dist\screenshots\desktop'),
    [ValidateSet('en', 'zh-CN')][string]$Language = 'en',
    [ValidateSet('all', 'light', 'dark')][string]$Theme = 'all',
    [ValidateSet('all', 'populated', 'error', 'empty')][string]$Scenario = 'all'
)

$ErrorActionPreference = 'Stop'
[Console]::InputEncoding = [System.Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
$OutputEncoding = [System.Text.UTF8Encoding]::new($false)
$env:PYTHONUTF8 = '1'

$testsRoot = Split-Path -Parent $PSScriptRoot
$repoRoot = Resolve-Path (Join-Path $testsRoot '..\..')
$safetyScript = Join-Path $testsRoot 'safety_check.ps1'

if (-not $App) {
    $candidates = @(
        (Join-Path $repoRoot 'ClashModern\app\build\windows\x64\runner\Release\ModernSparkle.exe'),
        (Join-Path $repoRoot 'ClashModern\app\build\windows\x64\runner\Debug\ModernSparkle.exe')
    )
    $App = $candidates | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
    if (-not $App) {
        throw "Could not locate ModernSparkle.exe; pass -App explicitly."
    }
}
$App = (Resolve-Path -LiteralPath $App).Path

Add-Type -AssemblyName System.Drawing
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class CmUiProbe {
    [StructLayout(LayoutKind.Sequential)] public struct Rect { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] public struct Point { public int X, Y; }
    [DllImport("user32.dll")] public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr ctx);
    [DllImport("user32.dll")] public static extern uint GetDpiForWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool GetClientRect(IntPtr hwnd, out Rect rect);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hwnd, out Rect rect);
    [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr hwnd, IntPtr dc, uint flags);
    [DllImport("user32.dll")] public static extern IntPtr GetWindow(IntPtr hwnd, uint cmd);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr hwnd, uint msg, IntPtr wp, IntPtr lp);
    [DllImport("user32.dll")] public static extern bool ClientToScreen(IntPtr hwnd, ref Point p);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hwnd, IntPtr after, int x, int y, int width, int height, uint flags);
}
'@
[void][CmUiProbe]::SetThreadDpiAwarenessContext([IntPtr](-4))

New-Item -ItemType Directory -Force -Path $Output | Out-Null
$Output = (Resolve-Path -LiteralPath $Output).Path

$tempRoot = Join-Path ([IO.Path]::GetTempPath()) ("cm-ui-" + [Guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force -Path $tempRoot | Out-Null
$baselineFile = Join-Path $tempRoot 'safety_baseline.json'

& $safetyScript -RepoRoot $repoRoot -BaselinePath $baselineFile -SaveBaseline | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Initial safety_check failed' }

function Get-FreePort {
    $l = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
    $l.Start()
    $p = $l.LocalEndpoint.Port
    $l.Stop()
    return $p
}

function Get-WindowCapture([IntPtr]$hwnd) {
    $r = [CmUiProbe+Rect]::new()
    if (-not [CmUiProbe]::GetClientRect($hwnd, [ref]$r)) { throw 'GetClientRect failed' }
    $w = [Math]::Max(1, $r.Right - $r.Left)
    $h = [Math]::Max(1, $r.Bottom - $r.Top)
    $bmp = [Drawing.Bitmap]::new($w, $h, [Drawing.Imaging.PixelFormat]::Format24bppRgb)
    $g = [Drawing.Graphics]::FromImage($bmp)
    $dc = $g.GetHdc()
    try {
        if (-not [CmUiProbe]::PrintWindow($hwnd, $dc, 3)) {
            $g.ReleaseHdc($dc)
            $pt = [CmUiProbe+Point]::new()
            [void][CmUiProbe]::ClientToScreen($hwnd, [ref]$pt)
            $g.CopyFromScreen($pt.X, $pt.Y, 0, 0, $bmp.Size)
            $dc = [IntPtr]::Zero
        }
    } finally {
        if ($dc -ne [IntPtr]::Zero) { $g.ReleaseHdc($dc) }
        $g.Dispose()
    }
    return $bmp
}

function Get-ContentHash([Drawing.Bitmap]$bmp, [double]$scale) {
    # Hash the content viewport only (right of the 172px rail, below the 28px titlebar).
    $x = [Math]::Min($bmp.Width - 2, [int](174 * $scale))
    $y = [Math]::Min($bmp.Height - 2, [int](30 * $scale))
    $w = [Math]::Max(1, $bmp.Width - $x - 4)
    $h = [Math]::Max(1, $bmp.Height - $y - 4)
    $region = $bmp.Clone([Drawing.Rectangle]::new($x, $y, $w, $h), [Drawing.Imaging.PixelFormat]::Format24bppRgb)
    $ms = [IO.MemoryStream]::new()
    try {
        $region.Save($ms, [Drawing.Imaging.ImageFormat]::Bmp)
        return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($ms.ToArray()))
    } finally {
        $region.Dispose()
        $ms.Dispose()
    }
}

function Send-WindowClick([IntPtr]$view, [double]$scale, [double]$xLogical, [double]$yLogical) {
    # Drive the Flutter window with posted mouse messages (same pattern as
    # Native/tests/windows-layout.ps1 ClickView): WM_MOUSEMOVE, WM_LBUTTONDOWN,
    # WM_LBUTTONUP. Input must be posted to the child FLUTTERVIEW window; the
    # top-level FLUTTER_RUNNER_WIN32_WINDOW ignores posted mouse input. This
    # works without stealing focus, moves no cursor, and is DPI-correct via
    # physical client coordinates.
    $px = [int][Math]::Round($xLogical * $scale)
    $py = [int][Math]::Round($yLogical * $scale)
    $point = [IntPtr]((($py -band 0xFFFF) -shl 16) -bor ($px -band 0xFFFF))
    [void][CmUiProbe]::PostMessage($view, 512, [IntPtr]::Zero, $point)   # WM_MOUSEMOVE
    Start-Sleep -Milliseconds 60
    [void][CmUiProbe]::PostMessage($view, 513, [IntPtr]1, $point)        # WM_LBUTTONDOWN (MK_LBUTTON)
    Start-Sleep -Milliseconds 80
    [void][CmUiProbe]::PostMessage($view, 514, [IntPtr]::Zero, $point)   # WM_LBUTTONUP
    Start-Sleep -Milliseconds 300
}

function Wait-CoreListening([int]$port, [int]$timeoutSec = 20) {
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    while ((Get-Date) -lt $deadline) {
        $listening = Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue
        if ($listening) { return $true }
        Start-Sleep -Milliseconds 300
    }
    return $false
}

function Stop-ProcessTree {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([int]$rootPid, [string]$homePrefix)
    if (-not $PSCmdlet.ShouldProcess($homePrefix, 'Stop process tree')) { return }
    try {
        $p = Get-Process -Id $rootPid -ErrorAction SilentlyContinue
        if ($p -and -not $p.HasExited) {
            Stop-Process -Id $rootPid -Force -ErrorAction SilentlyContinue
        }
    } catch {
        Write-Verbose "Could not stop process $rootPid`: $($_.Exception.Message)"
    }
    $escaped = $homePrefix.Replace("'", "''").ToLowerInvariant()
    Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object {
        $_.CommandLine -and $_.CommandLine.ToLowerInvariant().Contains($escaped)
    } | ForEach-Object {
        Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue
    }
}

# Exact rail geometry (logical px) from _DesktopRail in app/lib/main.dart:
# titlebar 28 + SizedBox 12 + rates 2x19 + SizedBox 10 + divider 1 + list padding 6
# then 34px-high items. Item i center = 112 + 34*i.
$railItemCentersY = @(0..7 | ForEach-Object { 112.0 + 34.0 * $_ })

$themes = switch ($Theme) {
    'light' { @('light') }
    'dark'  { @('dark') }
    default { @('light', 'dark') }
}
$scenarios = switch ($Scenario) {
    'populated' { @('populated') }
    'error'     { @('error') }
    'empty'     { @('empty') }
    default     { @('populated', 'error', 'empty') }
}

$views = @('general', 'proxies', 'profiles', 'logs', 'connections', 'rules', 'settings', 'core')
$summary = [System.Collections.Generic.List[object]]::new()

function New-ScenarioHome {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([string]$scenario, [string]$themeMode, [string]$language, [string]$tempRoot)
    $runDir = Join-Path $tempRoot "run-$scenario-$themeMode"
    $homeDir = Join-Path $runDir 'home'
    $legacyDir = Join-Path $runDir 'legacy'
    $profilesDir = Join-Path $homeDir 'profiles'
    if (-not $PSCmdlet.ShouldProcess($runDir, 'Create scenario home')) {
        return @{ home = $homeDir; legacy = $legacyDir; mixedPort = 0 }
    }
    New-Item -ItemType Directory -Force -Path $profilesDir, (Join-Path $legacyDir 'profiles') | Out-Null

    $mixedPort = Get-FreePort
    $settingsObj = [ordered]@{
        'mode' = 'rule'
        'log-level' = 'info'
        'mixed-port' = $mixedPort
        'language' = $language
        'theme' = $themeMode
        'systemTheme' = $false
        'darkMode' = ($themeMode -eq 'dark')
        'showNotifications' = $false
        'randomMixedPort' = $false
        'serviceMode' = $false
        'autoLaunch' = $false
        'hideAfterStartup' = $false
        'allow-lan' = $false
        'ipv6' = $true
    }
    $settingsObj | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $homeDir 'settings.yaml') -Encoding utf8NoBOM

    if ($scenario -eq 'populated' -or $scenario -eq 'error') {
        $listObj = [ordered]@{
            index = 0
            files = @(
                [ordered]@{
                    name = 'Demo Subscription'
                    time = 'sub-demo.yml'
                    url = 'https://example.invalid/sub.yaml'
                    homeWeb = 'https://example.invalid/'
                    subInfo = [ordered]@{
                        upload = 1073741824
                        download = 4294967296
                        total = 10737418240
                        expire = 1924922096
                    }
                    selected = @([ordered]@{ name = 'Proxy'; now = 'HK-Edge-01' })
                },
                [ordered]@{
                    name = 'Local Workbench'
                    time = 'local-demo.yml'
                    url = ''
                }
            )
        }
        $listObj | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $profilesDir 'list.yml') -Encoding utf8NoBOM

        $sampleYaml = @(
            'proxies:',
            '  - { name: HK-Edge-01, type: http, server: 127.0.0.1, port: 65531 }',
            '  - { name: JP-Edge-02, type: http, server: 127.0.0.1, port: 65532 }',
            '  - { name: US-Edge-03, type: http, server: 127.0.0.1, port: 65533 }',
            'proxy-groups:',
            '  - { name: Proxy, type: select, proxies: [HK-Edge-01, JP-Edge-02, US-Edge-03, DIRECT] }',
            '  - { name: Streaming, type: select, proxies: [Proxy, DIRECT, REJECT] }',
            'rules:',
            '  - DOMAIN-SUFFIX,example.invalid,Proxy',
            '  - DOMAIN-SUFFIX,media.invalid,Streaming',
            '  - MATCH,Proxy'
        )
        [IO.File]::WriteAllLines((Join-Path $profilesDir 'sub-demo.yml'), $sampleYaml, [Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllLines((Join-Path $profilesDir 'local-demo.yml'), $sampleYaml, [Text.UTF8Encoding]::new($false))
    }
    # empty scenario intentionally leaves profiles/ without list.yml.

    return @{ home = $homeDir; legacy = $legacyDir; mixedPort = $mixedPort }
}

try {
    foreach ($scenario in $scenarios) {
        foreach ($themeMode in $themes) {
            $h = New-ScenarioHome $scenario $themeMode $Language $tempRoot
            $homeDir = $h.home
            $legacyDir = $h.legacy
            $mixedPort = $h.mixedPort

            $prevModernHome = $env:CFW_MODERN_HOME
            $prevLegacyHome = $env:CFW_LEGACY_HOME
            $prevCore = $env:CFW_CORE
            $env:CFW_MODERN_HOME = $homeDir
            $env:CFW_LEGACY_HOME = $legacyDir
            if ($scenario -eq 'error') {
                # Nonexistent core binary: engine opens, core start fails -> disconnected state.
                $env:CFW_CORE = Join-Path $tempRoot 'missing-core\mihomo-missing.exe'
            } else {
                $env:CFW_CORE = $prevCore
            }

            $extraArgs = @()
            if ($scenario -eq 'error') { $extraArgs = @('--core', $env:CFW_CORE) }
            $pro = Start-Process -FilePath $App -ArgumentList (@('--home', $homeDir, '--legacy', $legacyDir) + $extraArgs) -PassThru
            try {
                $hwnd = [IntPtr]::Zero
                for ($i = 0; $i -lt 100; $i++) {
                    $pro.Refresh()
                    $hwnd = $pro.MainWindowHandle
                    if ($hwnd -ne [IntPtr]::Zero) {
                        $wr = [CmUiProbe+Rect]::new()
                        [void][CmUiProbe]::GetClientRect($hwnd, [ref]$wr)
                        if (($wr.Right - $wr.Left) -ge 800 -and ($wr.Bottom - $wr.Top) -ge 550) { break }
                    }
                    if ($pro.HasExited) { throw "ClashModern exited unexpectedly ($($pro.ExitCode))" }
                    Start-Sleep -Milliseconds 180
                }
                if ($hwnd -eq [IntPtr]::Zero) { throw 'Timed out waiting for ClashModern main window' }

                $scale = [CmUiProbe]::GetDpiForWindow($hwnd) / 96.0
                $view = [CmUiProbe]::GetWindow($hwnd, 5)
                if ($view -eq [IntPtr]::Zero) { $view = $hwnd }

                if ($scenario -eq 'populated') {
                    $ready = Wait-CoreListening $mixedPort 20
                    if (-not $ready) { Write-Warning "Mihomo did not listen on mixed port $mixedPort within 20s (scenario populated)" }
                }
                # Allow the UI to run at least one 1s poll cycle and settle.
                Start-Sleep -Milliseconds 2500

                # Verify minimum window clamp (850x603 logical)
                [void][CmUiProbe]::SetWindowPos($hwnd, [IntPtr]::Zero, 80, 80, [int](700 * $scale), [int](500 * $scale), 0x0004)
                Start-Sleep -Milliseconds 250
                $clampRect = [CmUiProbe+Rect]::new()
                [void][CmUiProbe]::GetWindowRect($hwnd, [ref]$clampRect)
                $clampedW = [Math]::Round(($clampRect.Right - $clampRect.Left) / $scale)
                $clampedH = [Math]::Round(($clampRect.Bottom - $clampRect.Top) / $scale)
                if ($clampedW -lt 850 -or $clampedH -lt 603) {
                    throw "Window minimum size clamp failed: got ${clampedW}x${clampedH}, expected >= 850x603"
                }

                $sizes = if ($scenario -eq 'populated') {
                    @(@{ w = 850; h = 603 }, @{ w = 1280; h = 800 })
                } else {
                    @(@{ w = 850; h = 603 })
                }

                foreach ($sz in $sizes) {
                    $targetW = $sz.w
                    $targetH = $sz.h
                    [void][CmUiProbe]::SetWindowPos($hwnd, [IntPtr](-1), 60, 40, [int]($targetW * $scale), [int]($targetH * $scale), 0x0040)
                    Start-Sleep -Milliseconds 350

                    $viewHashes = [System.Collections.Generic.HashSet[string]]::new()
                    for ($vi = 0; $vi -lt $views.Count; $vi++) {
                        $vname = $views[$vi]
                        $clickY = $railItemCentersY[$vi]
                        Send-WindowClick $view $scale 86.0 $clickY
                        Start-Sleep -Milliseconds 280

                        $bmp = Get-WindowCapture $hwnd
                        try {
                            $hash = Get-ContentHash $bmp $scale
                            [void]$viewHashes.Add($hash)
                            $outFile = Join-Path $Output ("{0}-{1}-{2}x{3}-{4}.png" -f $scenario, $themeMode, $targetW, $targetH, $vname)
                            $bmp.Save($outFile, [Drawing.Imaging.ImageFormat]::Png)
                            $summary.Add([ordered]@{
                                scenario = $scenario
                                theme = $themeMode
                                size = "${targetW}x${targetH}"
                                view = $vname
                                file = $outFile
                                width = $bmp.Width
                                height = $bmp.Height
                                contentHash = $hash
                            })
                        } finally {
                            $bmp.Dispose()
                        }
                    }
                    if ($viewHashes.Count -lt 6) {
                        Write-Warning "Only $($viewHashes.Count)/$($views.Count) distinct content hashes detected for $scenario ${themeMode} ${targetW}x${targetH}; verify rail click coordinates against rendered layout."
                    }
                }
            } finally {
                $env:CFW_MODERN_HOME = $prevModernHome
                $env:CFW_LEGACY_HOME = $prevLegacyHome
                $env:CFW_CORE = $prevCore
                if ($pro -and -not $pro.HasExited) {
                    Stop-ProcessTree -rootPid $pro.Id -homePrefix $homeDir
                }
                Start-Sleep -Milliseconds 400
            }
        }
    }
} finally {
    & $safetyScript -RepoRoot $repoRoot -BaselinePath $baselineFile -VerifyBaseline | Out-Null
    $safetyRc = $LASTEXITCODE
    Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
    if ($safetyRc -ne 0) {
        throw 'Post-run safety_check failed!'
    }
}

$summary | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $Output 'capture-summary.json') -Encoding utf8NoBOM
$result = [ordered]@{
    ok = $true
    outputDir = $Output
    captures = @($summary)
}
$result | ConvertTo-Json -Depth 6
