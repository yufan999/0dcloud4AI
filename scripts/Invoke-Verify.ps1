<#
.SYNOPSIS
    Read-only verification V1-V7.

.DESCRIPTION
    V1 proxy port listening      (local, read-only)
    V2 proxy tunnel reachable    (network; only with -IncludeNetwork)
    V3 app processes running     (local, read-only)
    V4 settings.json proxy keys  (local, read-only)
    V5 child env inheritance     (manual, Process Explorer)
    V6 log signature scan        (local, read-only)
    V7 causal test               (manual: stop the proxy, the app must fail)

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\scripts\Invoke-Verify.ps1

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\scripts\Invoke-Verify.ps1 -IncludeNetwork
#>
[CmdletBinding()]
param(
    [string]$App = 'antigravity',
    [string]$ProfilePath,
    [string]$ExePath,
    [switch]$IncludeNetwork
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (-not $ProfilePath) { $ProfilePath = Join-Path $root ('config\' + $App + '.profile.json') }

Import-Module (Join-Path $PSScriptRoot 'Ag.psm1') -Force

$profile = Import-AgProfile -Path $ProfilePath
$install = Resolve-AgInstall -Profile $profile

if ($ExePath) {
    $install.Found = Test-Path -LiteralPath $ExePath
    $install.ExePath = $ExePath
    if (-not $install.SettingsPath) {
        $install.SettingsPath = Join-Path (Join-Path $env:APPDATA 'Antigravity') 'User\settings.json'
    }
}

$result = Invoke-AgVerify -Profile $profile -Install $install -IncludeNetwork:$IncludeNetwork

Write-Host ''
Write-Host '=== 0dcloud4AI :: verify (read-only) ===' -ForegroundColor Cyan
Write-Host ('Proxy: ' + $profile.proxy.url)
Write-Host ''

foreach ($row in $result.Rows) {
    $color = 'Gray'
    switch ($row.Status) {
        'Pass'   { $color = 'Green' }
        'Fail'   { $color = 'Red' }
        'Skip'   { $color = 'DarkGray' }
        'Manual' { $color = 'Yellow' }
    }
    Write-Host ('  ' + $row.Id + '  ' + $row.Status.PadRight(6) + '  ' + $row.Name) -ForegroundColor $color
    Write-Host ('        ' + $row.Detail) -ForegroundColor DarkGray
}

Write-Host ''
switch ($result.Overall) {
    'Pass'        { Write-Host 'Overall: PASS' -ForegroundColor Green }
    'NeedsReview' { Write-Host 'Overall: PASS so far, but V5 and V7 are manual.' -ForegroundColor Yellow }
    default       { Write-Host 'Overall: FAIL - see the red rows above.' -ForegroundColor Red }
}
Write-Host ''
