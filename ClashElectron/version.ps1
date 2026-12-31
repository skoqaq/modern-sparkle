# Pure ASCII, Windows PowerShell 5.1 compatible version helper.
# Single source of truth lives in <repoRoot>\VERSION (e.g. 2027.01.001).

function Get-CfwReleaseVersion {
    param([string]$Override = '')
    $repoRoot = Split-Path -Parent $PSScriptRoot
    $raw = if ([string]::IsNullOrWhiteSpace($Override)) {
        $versionFile = Join-Path $repoRoot 'VERSION'
        if (-not (Test-Path -LiteralPath $versionFile -PathType Leaf)) {
            throw "VERSION file missing: $versionFile"
        }
        [IO.File]::ReadAllText($versionFile, [Text.UTF8Encoding]::new($false)).Trim()
    } else {
        $Override.Trim()
    }
    if ($raw -notmatch '^20[0-9]{2}\.(0[1-9]|1[0-2])(\.[0-9]{3})?$') {
        throw "Invalid release version: '$raw' (expected YYYY.mm or YYYY.mm.NNN)"
    }
    return $raw
}

function ConvertTo-CfwPeVersion {
    param([Parameter(Mandatory)][string]$ReleaseVersion)
    if ($ReleaseVersion.Trim() -notmatch '^([0-9]{4})\.0?([0-9]{1,2})(?:\.0*([0-9]+))?$') {
        throw "Cannot convert release version '$ReleaseVersion' to 4-part PE version."
    }
    $year = [int]$Matches[1]
    $month = [int]$Matches[2]
    $patch = if ($Matches[3]) { [int]$Matches[3] } else { 0 }
    return "$year.$month.$patch.0"
}
