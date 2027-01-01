#Requires -Version 7.0
# Emit docs/test/control-matrix-seed.csv from preferences.json (no user secrets).
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$pref = Join-Path $root 'ClashModern\core\src\preferences.json'
$out = Join-Path $root 'docs\test\control-matrix-seed.csv'
$data = Get-Content -LiteralPath $pref -Raw -Encoding utf8 | ConvertFrom-Json
$l2keys = [System.Collections.Generic.HashSet[string]]::new([string[]]@(
    'renew-secret', 'lightweightMode', 'forceQuit', 'reset', 'purgeUserData'
))
$rows = @('page,control_key,label_en,type,platform,danger,automation_status,notes')
foreach ($g in $data) {
    $page = $g.en
    $gplat = if ($g.PSObject.Properties['platform']) { $g.platform } else { 'all' }
    foreach ($it in $g.items) {
        $key = $it.key
        $t = $it.type
        $plat = if ($it.PSObject.Properties['platform']) { $it.platform } else { $gplat }
        $danger = if ($l2keys.Contains($key) -or $key -match 'service|tun|proxy|uwp|tap') { 'L2' }
                  elseif ($t -in 'action', 'document') { 'L1' } else { 'L0' }
        $rows += ('"{0}","{1}","{2}","{3}","{4}","{5}","Blocked","static-seed"' -f $page, $key, $it.en, $t, $plat, $danger)
    }
}
$views = @(
    'general_view', 'proxies_view', 'profiles_view', 'logs_view', 'connections_view',
    'rules_view', 'settings_view', 'core_view', 'profile_editor_view', 'core_tools_dialogs', 'main_nav_mobile_hub'
)
foreach ($v in $views) {
    $rows += ('"UI::{0}","*","(view widgets)","mixed","all","L0","Blocked","enumerate in Batch A2"' -f $v)
}
$rows += '"installer","wizard-*","Inno wizard buttons","button","windows","L2","Pass-sample","DelTree Modern+Native on VM"'
New-Item -ItemType Directory -Force -Path (Split-Path $out) | Out-Null
$rows | Set-Content -LiteralPath $out -Encoding utf8
Write-Host "wrote $($rows.Count - 1) rows -> $out"