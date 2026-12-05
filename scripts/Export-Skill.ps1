<#
.SYNOPSIS
    Builds a distributable skill package under dist\.

.DESCRIPTION
    Stages a clean copy of the skill (no out artifacts, no dist, no .git),
    checks the required layout, then compresses it to dist\<skill>-<version>.zip.
    Dependency-free: no Python needed. When python plus the skill-creator
    validator happen to be present, the official validation runs as an extra gate.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\scripts\Export-Skill.ps1

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\scripts\Export-Skill.ps1 -Version 0.1.2 -OutputDir D:\releases
#>
[CmdletBinding()]
param(
    [string]$OutputDir,
    [string]$Version = '0.1.4',
    [switch]$SkipValidate
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$root = Split-Path -Parent $PSScriptRoot
if (-not $OutputDir) { $OutputDir = Join-Path $root 'dist' }

$skillName = '0dcloud4ai'
$stageRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('skillpkg-' + [guid]::NewGuid().ToString('N'))
$stage = Join-Path $stageRoot $skillName

$required = @('SKILL.md', 'scripts\Ag.psm1', 'scripts\Invoke-Plan.ps1', 'references\01-architecture.md')
$includes = @('SKILL.md', 'README.md', 'CHANGELOG.md', 'LICENSE', 'PROJECT_DRAFT.md',
    'config', 'scripts', 'references', 'assets', 'tests')

Write-Host ''
Write-Host ('=== export skill: ' + $skillName + ' v' + $Version + ' ===') -ForegroundColor Cyan
Write-Host ''

try {
    New-Item -ItemType Directory -Path $stage -Force | Out-Null

    foreach ($item in $includes) {
        $src = Join-Path $root $item
        if (-not (Test-Path -LiteralPath $src)) {
            Write-Host ('  skip missing: ' + $item) -ForegroundColor DarkGray
            continue
        }
        Copy-Item -LiteralPath $src -Destination $stage -Recurse -Force
    }

    # out\ ships empty on purpose; artifacts are machine-specific.
    $stageOut = Join-Path $stage 'out'
    New-Item -ItemType Directory -Path $stageOut -Force | Out-Null
    New-Item -ItemType File -Path (Join-Path $stageOut '.gitkeep') -Force | Out-Null

    foreach ($rel in $required) {
        $p = Join-Path $stage $rel
        if (-not (Test-Path -LiteralPath $p)) { throw ('Required file missing from package: ' + $rel) }
    }

    $front = Get-Content -LiteralPath (Join-Path $stage 'SKILL.md') -TotalCount 6 -Encoding UTF8
    $head = $front -join "`n"
    if ($head -notmatch '(?m)^name:') { throw 'SKILL.md frontmatter is missing the name field.' }
    if ($head -notmatch '(?m)^description:') { throw 'SKILL.md frontmatter is missing the description field.' }

    $validator = Get-ChildItem -Path (Join-Path $env:LOCALAPPDATA 'Programs\WorkBuddy\versions') `
        -Filter 'quick_validate.py' -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1

    # The Microsoft Store alias resolves but is not a real interpreter (exit 9009),
    # so probe it instead of trusting Get-Command.
    $pythonExe = $null
    $probe = Get-Command python -ErrorAction SilentlyContinue
    if ($probe) {
        $verText = (& $probe.Source --version 2>&1 | Out-String).Trim()
        if ($LASTEXITCODE -eq 0 -and $verText -match 'Python 3') { $pythonExe = $probe.Source }
    }

    if (-not $SkipValidate -and $pythonExe -and $validator) {
        $out = & $pythonExe $validator.FullName $stage 2>&1
        $text = ($out | Out-String).Trim()
        if ($text -match 'valid') {
            Write-Host ('  validate: ' + $text) -ForegroundColor Green
        } else {
            throw ('Skill validation failed: ' + $text)
        }
    } else {
        Write-Host '  validate: skipped (no working python 3 or validator found)' -ForegroundColor DarkYellow
    }

    if (-not (Test-Path -LiteralPath $OutputDir)) {
        New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null
    }
    $zipPath = Join-Path $OutputDir ($skillName + '-' + $Version + '.zip')
    if (Test-Path -LiteralPath $zipPath) { [System.IO.File]::Delete($zipPath) }

    Compress-Archive -Path $stage -DestinationPath $zipPath -CompressionLevel Optimal
    $size = (Get-Item -LiteralPath $zipPath).Length

    Write-Host ''
    Write-Host ('  packaged: ' + $zipPath) -ForegroundColor Green
    Write-Host ('  size    : ' + [math]::Round($size / 1KB, 1) + ' KB') -ForegroundColor DarkGray
    Write-Host ''
    Write-Host 'Install with: Copy-Item -Recurse -Force <extracted>\0dcloud4ai $env:USERPROFILE\.workbuddy\skills\' -ForegroundColor Cyan
    Write-Host ''
}
finally {
    if (Test-Path -LiteralPath $stageRoot) {
        [System.IO.Directory]::Delete($stageRoot, $true)
    }
}

