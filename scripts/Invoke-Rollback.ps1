<#
.SYNOPSIS
    Reverts what Invoke-Apply.ps1 created.

.DESCRIPTION
    Reads out\manifest.json and:
      * restores the newest settings.json.bak-* next to the app's settings file
      * deletes generated artifacts (launcher, rules, optional scripts)
      * deletes the manifest itself
    User data (settings beyond the four proxy keys, credentials, workspaces) is
    never touched beyond the restore of the backup file.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\scripts\Invoke-Rollback.ps1 -PlanOnly

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\scripts\Invoke-Rollback.ps1 -Force
#>
[CmdletBinding()]
param(
    [string]$App = 'antigravity',
    [string]$OutDir,
    [switch]$PlanOnly,
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (-not $OutDir) { $OutDir = Join-Path $root 'out' }
$manifestPath = Join-Path $OutDir ('manifest-' + $App + '.json')

Import-Module (Join-Path $PSScriptRoot 'Ag.psm1') -Force

Write-Host ''
Write-Host ('=== 0dcloud4AI :: rollback (' + $App + ') ===') -ForegroundColor Cyan
Write-Host ''

if (-not (Test-Path -LiteralPath $manifestPath)) {
    Write-Host ('No ' + $manifestPath + ' found. Nothing was applied for this app, or it was already rolled back.') -ForegroundColor Yellow
    Write-Host ''
    return
}

$manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
foreach ($item in @($manifest.items)) {
    Write-Host ('  [' + $item.Kind + '] ' + $item.Path) -ForegroundColor White
}
Write-Host ''

if ($PlanOnly) {
    Write-Host 'PlanOnly: nothing changed.' -ForegroundColor Green
    return
}

if (-not $Force) {
    $answer = Read-Host 'Restore backup and delete these artifacts? Type yes to continue'
    if ($answer -ne 'yes') {
        Write-Host 'Aborted. Nothing changed.' -ForegroundColor Yellow
        return
    }
}

$result = Invoke-AgRollback -OutDir $OutDir -ManifestPath $manifestPath -Confirm:$false

Write-Host '--- Result ---' -ForegroundColor Yellow
foreach ($p in @($result.Restored)) { Write-Host ('  restored: ' + $p) -ForegroundColor Green }
foreach ($p in @($result.Removed))  { Write-Host ('  removed : ' + $p) -ForegroundColor Gray }
Write-Host ('  ' + $result.Note)
Write-Host ''
Write-Host 'Manual check: Settings > Network > Proxy should show the system proxy OFF.' -ForegroundColor Cyan
Write-Host ''
