<#
.SYNOPSIS
    Read-only status and action plan. Changes nothing.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\scripts\Invoke-Plan.ps1

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\scripts\Invoke-Plan.ps1 -Json
#>
[CmdletBinding()]
param(
    [string]$App = 'antigravity',
    [string]$ProfilePath,
    [string]$ExePath,
    [string]$ProxyGroup,
    [switch]$Json
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (-not $ProfilePath) { $ProfilePath = Join-Path $root ('config\' + $App + '.profile.json') }
$outDir = Join-Path $root 'out'

Import-Module (Join-Path $PSScriptRoot 'Ag.psm1') -Force

$profile = Import-AgProfile -Path $ProfilePath
$install = Resolve-AgInstall -Profile $profile

if ($ProxyGroup) {
    # In-memory only: the plan never writes. Use Invoke-Apply to persist.
    $profile.clash.proxyGroup = $ProxyGroup
    $profile.clash.proxyGroupConfirmed = $true
}

if ($ExePath) {
    $full = [System.IO.Path]::GetFullPath($ExePath)
    $install.Found = Test-Path -LiteralPath $full
    $install.ExePath = $full
    $install.InstallDir = Split-Path -Parent $full
    if (-not $install.SettingsPath) {
        $install.SettingsPath = Join-Path (Join-Path $env:APPDATA 'Antigravity') 'User\settings.json'
    }
}

$plan = New-AgPlan -Profile $profile -Install $install -OutDir $outDir

if ($Json) {
    [pscustomobject]@{
        profile      = $ProfilePath
        install      = $install
        plan         = $plan
        configValid  = $true
    } | ConvertTo-Json -Depth 8
    return
}

Write-Host ''
Write-Host '=== 0dcloud4AI :: plan (read-only) ===' -ForegroundColor Cyan
Write-Host ''
Write-Host ('Profile : ' + $ProfilePath)
Write-Host ('Output  : ' + $outDir)
Write-Host ('Proxy   : ' + $profile.proxy.url)
$groupState = ''
if (-not [bool]$profile.clash.proxyGroupConfirmed) { $groupState = '  <- unconfirmed placeholder' }
Write-Host ('Group   : ' + [string]$profile.clash.proxyGroup + $groupState)
Write-Host ''

Write-Host '--- Discovery ---' -ForegroundColor Yellow
if ($install.Found) {
    Write-Host ('  variant         : ' + $install.VariantId + ' (' + $install.DisplayName + ')')
    Write-Host ('  install dir     : ' + $install.InstallDir)
    Write-Host ('  main executable : ' + $install.ExePath)
    Write-Host ('  language server : ' + $(if ($install.LanguageServerPath) { $install.LanguageServerPath } else { 'NOT FOUND' }))
    Write-Host ('  settings.json   : ' + $(if ($install.SettingsPath) { $install.SettingsPath } else { 'n/a (launcher only)' }))
    Write-Host ('  log dir         : ' + $install.LogDir)
} else {
    Write-Host '  app NOT FOUND on this machine.' -ForegroundColor Red
}
foreach ($note in @($install.Notes)) {
    Write-Host ('  note: ' + $note) -ForegroundColor DarkYellow
}
Write-Host ''

Write-Host '--- Planned actions ---' -ForegroundColor Yellow
foreach ($step in $plan) {
    $flag = 'SKIP'
    $color = 'DarkGray'
    if ($step.Enabled) { $flag = 'DO  '; $color = 'White' }
    Write-Host ('  [' + $flag + '] ' + $step.Id + '  ' + $step.Title) -ForegroundColor $color
    Write-Host ('         artifact : ' + $step.Artifact) -ForegroundColor DarkGray
    Write-Host ('         detail   : ' + $step.Detail) -ForegroundColor DarkGray
    if ($step.RequiresAdmin) {
        Write-Host '         note     : requires an elevated shell (not executed by this tool)' -ForegroundColor DarkYellow
    }
}
Write-Host ''
Write-Host 'Nothing was written. To apply: scripts\Invoke-Apply.ps1' -ForegroundColor Green
Write-Host ''
