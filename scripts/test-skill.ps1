<#
.SYNOPSIS
    CI entry point. Runs the self-test suite.

.DESCRIPTION
    Kept at this path because the repository workflow calls it. The real suite
    lives in tests\Run-Tests.ps1.
#>
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
& (Join-Path $root 'tests\Run-Tests.ps1')
exit $LASTEXITCODE
