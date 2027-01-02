# Read-only: extract tray-related string literals from unpacked CFW 0.20.21 main.js
$Main = Join-Path $PSScriptRoot '..' '.build' 'cfw-0.20.21-reference' 'app-asar' 'dist' 'electron' 'main.js'
if (-not (Test-Path -LiteralPath $Main)) {
    Write-Error "Missing $Main (run 7z + asar extract first)"
    exit 1
}
$text = [IO.File]::ReadAllText($Main)
$needles = @(
    'double-click', 'doubleClick', 'setToolTip', 'popUpContextMenu', 'tray_normal', 'tray_reverse',
    'useModeIcons', 'iconDefault', 'trayOrders', 'tray-status', 'hideTrayIcon', 'on(`"click`")', ".on('click'"
)
foreach ($n in $needles) {
    if ($text.Contains($n)) { Write-Output "hit: $n" }
}
$trayMatches = [regex]::Matches($text, 'tray[A-Za-z_./\-]{0,40}')
$uniq = $trayMatches | ForEach-Object { $_.Value } | Sort-Object -Unique
Write-Output '--- tray tokens ---'
$uniq | Select-Object -First 40
# Context around popUpContextMenu
$idx = $text.IndexOf('popUpContextMenu')
if ($idx -ge 0) {
    $start = [Math]::Max(0, $idx - 400)
    $len = [Math]::Min(900, $text.Length - $start)
    Write-Output '--- popUpContextMenu context ---'
    Write-Output $text.Substring($start, $len)
}
$clickIdx = $text.IndexOf('m.on("click",S)')
if ($clickIdx -lt 0) { $clickIdx = $text.IndexOf("m.on('click',S)") }
if ($clickIdx -ge 0) {
    $sIdx = $text.LastIndexOf('function S(', $clickIdx)
    if ($sIdx -ge 0) {
        Write-Output '--- function S ---'
        Write-Output $text.Substring($sIdx, [Math]::Min(500, $text.Length - $sIdx))
    }
}