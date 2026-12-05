<#
.SYNOPSIS
    Generates the launcher / rules / optional scripts, then patches settings.json.

.DESCRIPTION
    Writes into <root>\out and, unless -SkipSettings, merges four proxy keys into
    the application's settings.json after making a timestamped backup.
    Never touches the firewall, never starts the proxy, never starts the app.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\scripts\Invoke-Apply.ps1 -PlanOnly

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\scripts\Invoke-Apply.ps1 -Force
#>
[CmdletBinding()]
param(
    [string]$App = 'antigravity',
    [string]$ProfilePath,
    [string]$ExePath,
    [string]$OutDir,
    [string]$ProxyGroup,
    [switch]$SkipSettings,
    [switch]$PlanOnly,
    [switch]$IncludeOptional,
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (-not $ProfilePath) { $ProfilePath = Join-Path $root ('config\' + $App + '.profile.json') }
if (-not $OutDir) { $OutDir = Join-Path $root 'out' }

Import-Module (Join-Path $PSScriptRoot 'Ag.psm1') -Force

$profile = Import-AgProfile -Path $ProfilePath
$install = Resolve-AgInstall -Profile $profile

if ($IncludeOptional) {
    # In-memory only. The profile file on disk stays untouched.
    $profile.firewall.enabled = $true
    $profile.localRelay.enabled = $true
}

if ($ProxyGroup) {
    # Applied in memory now; persisted to the profile only after the confirmation gate.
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

if (-not (Test-Path -LiteralPath $OutDir)) {
    New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
}

$plan = New-AgPlan -Profile $profile -Install $install -OutDir $OutDir
$active = @($plan | Where-Object { $_.Enabled })

Write-Host ''
Write-Host '=== 0dcloud4AI :: apply ===' -ForegroundColor Cyan
Write-Host ''
foreach ($step in $active) {
    Write-Host ('  ' + $step.Id + '  ' + $step.Title) -ForegroundColor White
    Write-Host ('        -> ' + $step.Artifact) -ForegroundColor DarkGray
}
if (-not $install.Found) {
    Write-Host '  Application not found: launcher and settings patch will be skipped.' -ForegroundColor Red
    Write-Host '  Pass -ExePath "<full path to Antigravity.exe>" to override.' -ForegroundColor Red
}
Write-Host ''

if ($PlanOnly) {
    Write-Host 'PlanOnly: nothing written.' -ForegroundColor Green
    return
}

if (-not $Force) {
    $answer = Read-Host 'Proceed? Type yes to write files and patch settings.json'
    if ($answer -ne 'yes') {
        Write-Host 'Aborted. Nothing changed.' -ForegroundColor Yellow
        return
    }
}

if ($ProxyGroup) {
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $profileBackup = $ProfilePath + '.bak-' + $stamp
    Copy-Item -LiteralPath $ProfilePath -Destination $profileBackup -Force
    Write-AgFile -Path $ProfilePath -Content ($profile | ConvertTo-Json -Depth 12)
    Write-Host ''
    Write-Host ('Profile updated: clash.proxyGroup = ' + $ProxyGroup + ' (confirmed)') -ForegroundColor Green
    Write-Host ('Profile backup : ' + $profileBackup) -ForegroundColor DarkGray
}

$manifest = Invoke-AgApply -Profile $profile -Install $install -OutDir $OutDir -SkipSettings:$SkipSettings -Confirm:$false

Write-Host ''
Write-Host '--- Written ---' -ForegroundColor Yellow
foreach ($item in @($manifest.items)) {
    Write-Host ('  [' + $item.Kind + '] ' + $item.Path) -ForegroundColor White
}
if (@($manifest.warnings).Count -gt 0) {
    Write-Host ''
    Write-Host '--- Warnings ---' -ForegroundColor DarkYellow
    foreach ($w in @($manifest.warnings)) { Write-Host ('  ! ' + $w) -ForegroundColor DarkYellow }
}
$appId = [string]$profile.app.id
Write-Host ''
Write-Host 'Next steps:' -ForegroundColor Green
Write-Host ('  1) Start the app ONLY via out\start-' + $appId + '.bat')
Write-Host ('  2) Paste out\clash-rules-' + $appId + '.yaml above the MATCH rule in 0dcloud')
Write-Host ('  3) Run scripts\Invoke-Verify.ps1 -App ' + $appId + ' -IncludeNetwork')
Write-Host ''
