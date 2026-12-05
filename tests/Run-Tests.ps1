<#
.SYNOPSIS
    Self-test suite. Runs entirely inside a temp directory.

.DESCRIPTION
    No network, no firewall, no admin rights, no writes outside %TEMP%.
    Exercises the deterministic parts: profile validation, settings merge,
    idempotency, artifact text and plan shape.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\tests\Run-Tests.ps1
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $root 'scripts\Ag.psm1') -Force

$script:Passed = 0
$script:Failed = 0
$script:Failures = New-Object System.Collections.Generic.List[string]

function Assert-True {
    param([bool]$Condition, [string]$Name, [string]$Detail = '')
    if ($Condition) {
        $script:Passed++
        Write-Host ('  PASS  ' + $Name) -ForegroundColor Green
    } else {
        $script:Failed++
        $script:Failures.Add($Name + $(if ($Detail) { ' :: ' + $Detail } else { '' }))
        Write-Host ('  FAIL  ' + $Name) -ForegroundColor Red
        if ($Detail) { Write-Host ('        ' + $Detail) -ForegroundColor DarkGray }
    }
}

function Assert-Equal {
    param($Expected, $Actual, [string]$Name)
    $ok = ($Expected -eq $Actual) -or ([string]$Expected -eq [string]$Actual)
    Assert-True -Condition $ok -Name $Name -Detail ("expected=[$Expected] actual=[$Actual]")
}

$tmp = Join-Path $env:TEMP ('0dcloud4ai-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tmp -Force | Out-Null

Write-Host ''
Write-Host '=== 0dcloud4AI :: self-test ===' -ForegroundColor Cyan
Write-Host ('temp: ' + $tmp)
Write-Host ''

try {
    $profilePath = Join-Path $root 'config\antigravity.profile.json'

    # T1 - profile loads and defaults are sane
    $profile = Import-AgProfile -Path $profilePath
    Assert-Equal 'http://127.0.0.1:17891' $profile.proxy.url 'T1 profile loads'
    Assert-Equal 17891 $profile.proxy.port 'T1 proxy port'
    Assert-True -Condition (@($profile.app.variants).Count -eq 2) -Name 'T1 two variants declared'
    Assert-True -Condition (@($profile.domains).Count -eq 4) -Name 'T1 four domain suffixes'

    # T2 - invalid port is rejected with a precise message
    $bad = Get-Content -LiteralPath $profilePath -Raw -Encoding UTF8 | ConvertFrom-Json
    $bad.proxy.port = 70000
    $badPath = Join-Path $tmp 'bad.profile.json'
    ($bad | ConvertTo-Json -Depth 12) | Set-Content -LiteralPath $badPath -Encoding UTF8
    $threw = $false
    $message = ''
    try {
        Import-AgProfile -Path $badPath | Out-Null
    } catch {
        $threw = $true
        $message = $_.Exception.Message
    }
    Assert-True -Condition ($threw -and ($message -match 'out of range')) -Name 'T2 rejects out-of-range port' -Detail $message

    # T3 - settings merge keeps existing keys and preserves an explicit strictSsl
    $settingsPath = Join-Path $tmp 'settings.json'
    '{"editor.fontSize": 14, "http.proxyStrictSSL": false}' | Set-Content -LiteralPath $settingsPath -Encoding UTF8
    $backup = Set-AgProxySettings -SettingsPath $settingsPath -ProxyUrl 'http://127.0.0.1:17891' `
        -Bypass @('localhost', '127.0.0.1', '::1') -Confirm:$false
    $cfg = Get-Content -LiteralPath $settingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-Equal 14 $cfg.'editor.fontSize' 'T3 keeps unrelated key'
    Assert-Equal 'http://127.0.0.1:17891' $cfg.'http.proxy' 'T3 writes http.proxy'
    Assert-Equal 'override' $cfg.'http.proxySupport' 'T3 writes proxySupport'
    Assert-Equal $false $cfg.'http.proxyStrictSSL' 'T3 does not overwrite user strictSsl'
    Assert-True -Condition ($backup -and (Test-Path -LiteralPath $backup)) -Name 'T3 backup created'

    # T4 - second patch produces identical output
    $first = Get-Content -LiteralPath $settingsPath -Raw -Encoding UTF8
    Set-AgProxySettings -SettingsPath $settingsPath -ProxyUrl 'http://127.0.0.1:17891' `
        -Bypass @('localhost', '127.0.0.1', '::1') -Confirm:$false | Out-Null
    $second = Get-Content -LiteralPath $settingsPath -Raw -Encoding UTF8
    Assert-Equal $first $second 'T4 patch is idempotent'

    # T5 - launcher carries every variable and the QUIC flag
    $fakeInstall = [pscustomobject]@{ Found = $true; ExePath = 'C:\Apps\Antigravity\Antigravity.exe' }
    $launcher = New-AgLauncherText -Profile $profile -Install $fakeInstall
    Assert-True -Condition ($launcher -match 'set "HTTP_PROXY=http://127\.0\.0\.1:17891"') -Name 'T5 HTTP_PROXY set'
    Assert-True -Condition ($launcher -match 'set "HTTPS_PROXY=http://127\.0\.0\.1:17891"') -Name 'T5 HTTPS_PROXY set'
    Assert-True -Condition ($launcher -match 'set "NO_PROXY=localhost,127\.0\.0\.1,::1"') -Name 'T5 NO_PROXY set'
    Assert-True -Condition ($launcher -match '--disable-quic') -Name 'T5 QUIC disabled'
    Assert-True -Condition ($launcher -match [regex]::Escape($fakeInstall.ExePath)) -Name 'T5 launches the app path'
    $isAscii = -not ($launcher.ToCharArray() | Where-Object { [int]$_ -gt 127 })
    Assert-True -Condition $isAscii -Name 'T5 launcher is pure ASCII (no BOM issues)'

    # T6 - clash fragment has one rule per domain
    $rules = New-AgClashRulesText -Profile $profile
    $domainRuleCount = ([regex]::Matches($rules, '(?m)^\s+- DOMAIN-SUFFIX,')).Count
    Assert-Equal 4 $domainRuleCount 'T6 four DOMAIN-SUFFIX rules'
    Assert-True -Condition ($rules -match 'DOMAIN-SUFFIX,googleapis\.com,') -Name 'T6 googleapis covered'

    # T7 - firewall script is fail-closed in shape and never auto-runs
    $fwScript = New-AgFirewallScriptText -Profile $profile -Install $fakeInstall
    Assert-True -Condition ($fwScript -match 'allow-loopback') -Name 'T7 loopback allow rule'
    Assert-True -Condition ($fwScript -match '128\.0\.0\.0-255\.255\.255\.255') -Name 'T7 blocks non-loopback IPv4'
    Assert-True -Condition ($fwScript -match '\-Remove') -Name 'T7 supports removal'
    Assert-True -Condition ($fwScript -match 'elevated') -Name 'T7 requires elevation'
    Assert-True -Condition (-not ($fwScript -match 'New-NetFirewallRule[^\r\n]*\|[^\r\n]*iex')) -Name 'T7 no hidden execution'

    # T8 - plan shape
    $outDir = Join-Path $tmp 'out'
    New-Item -ItemType Directory -Path $outDir -Force | Out-Null
    $plan = New-AgPlan -Profile $profile -Install $fakeInstall -OutDir $outDir
    Assert-Equal 6 (@($plan).Count) 'T8 six planned steps'
    Assert-Equal 'P1' (@($plan)[0].Id) 'T8 first step is discovery'
    Assert-True -Condition (@($plan | Where-Object { $_.Id -eq 'P6' })[0].Enabled -eq $true) -Name 'T8 firewall script generated by default (never executed)'
    Assert-True -Condition (@($plan | Where-Object { $_.Id -eq 'P2' })[0].Enabled -eq $true) -Name 'T8 launcher on when app found'

    # T10 - an unconfirmed proxy group must surface a warning, not fail silently
    # Built from a synthetic profile so the test does not depend on the live config.
    $warnProfile = Get-Content -LiteralPath $profilePath -Raw -Encoding UTF8 | ConvertFrom-Json
    $warnProfile.clash.proxyGroup = 'PROXY_GROUP_NAME'
    $warnProfile.clash.proxyGroupConfirmed = $false
    $warnPlan = New-AgPlan -Profile $warnProfile -Install $fakeInstall -OutDir $outDir
    $p4w = @($warnPlan | Where-Object { $_.Id -eq 'P4' })[0]
    Assert-True -Condition ($p4w.Detail -match 'WARNING') -Name 'T10 placeholder proxy group is flagged' -Detail ([string]$p4w.Detail)

    $warnProfile.clash.proxyGroup = 'Proxy'
    $warnProfile.clash.proxyGroupConfirmed = $true
    $okPlan = New-AgPlan -Profile $warnProfile -Install $fakeInstall -OutDir $outDir
    $p4ok = @($okPlan | Where-Object { $_.Id -eq 'P4' })[0]
    Assert-True -Condition ($p4ok.Detail -notmatch 'WARNING') -Name 'T10 confirmed group clears the warning' -Detail ([string]$p4ok.Detail)

    # T11 - Gemini App: the app rejects --proxy-server, so the profile uses the 'system'
    # strategy and the launcher must carry no proxy switch at all.
    $gProfile = Import-AgProfile -Path (Join-Path $root 'config\gemini.profile.json')
    Assert-Equal 'gemini' $gProfile.app.id 'T11 gemini profile loads'
    Assert-Equal 'system' $gProfile.app.proxyStrategy 'T11 system strategy declared'

    $gInstall = [pscustomobject]@{ Found = $true; ExePath = 'C:\Apps\Gemini\Gemini.exe' }
    $gLauncher = New-AgLauncherText -Profile $gProfile -Install $gInstall
    Assert-True -Condition ($gLauncher -notmatch '--proxy-server') -Name 'T11 launcher omits the banned proxy switch'
    Assert-True -Condition ($gLauncher -notmatch '--proxy-bypass-list') -Name 'T11 launcher omits the banned bypass list'
    Assert-True -Condition ($gLauncher -match '--disable-quic') -Name 'T11 QUIC switch kept (accepted by the app)'
    Assert-True -Condition ($gLauncher -match 'set "HTTP_PROXY=http://127\.0\.0\.1:17891"') -Name 'T11 env vars still exported for sidecars'

    $gPlan = New-AgPlan -Profile $gProfile -Install $gInstall -OutDir $outDir
    Assert-True -Condition (@($gPlan | Where-Object { $_.Id -eq 'P3' })[0].Enabled -eq $false) -Name 'T11 settings patch disabled for gemini'
    Assert-True -Condition (@($gPlan | Where-Object { $_.Id -eq 'P4' })[0].Artifact -like '*clash-rules-gemini.yaml') -Name 'T11 per-app rule artifact name'
    Assert-True -Condition (@($gPlan | Where-Object { $_.Id -eq 'P2' })[0].Artifact -like '*start-gemini.bat') -Name 'T11 per-app launcher name'

    # T12 - the 'chromium' strategy still emits switches for apps that allow them
    $chromeProfile = Import-AgProfile -Path (Join-Path $root 'config\gemini.profile.json')
    $chromeProfile.app.proxyStrategy = 'chromium'
    $chromeLauncher = New-AgLauncherText -Profile $chromeProfile -Install $gInstall
    Assert-True -Condition ($chromeLauncher -match '--proxy-server="http://127\.0\.0\.1:17891"') -Name 'T12 chromium strategy emits proxy-server'
    Assert-True -Condition ($chromeLauncher -match '--proxy-bypass-list="localhost;127\.0\.0\.1;::1;<local>"') -Name 'T12 chromium bypass list separators'

    # T9 - language server resolution follows the candidate list, then falls back to pattern search
    $fakeDir = Join-Path $tmp 'prog'
    New-Item -ItemType Directory -Path (Join-Path $fakeDir 'resources\bin') -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $fakeDir 'Antigravity.exe') -Value '' -Encoding ASCII
    Set-Content -LiteralPath (Join-Path $fakeDir 'resources\bin\language_server.exe') -Value '' -Encoding ASCII

    $p2 = Get-Content -LiteralPath $profilePath -Raw -Encoding UTF8 | ConvertFrom-Json
    $p2.app.variants[0].installDir = $fakeDir
    $p2.app.variants[0].settingsDir = (Join-Path $tmp 'settingsdir')
    $p2.app.variants[1].installDir = (Join-Path $tmp 'definitely-not-here')
    $p2Path = Join-Path $tmp 'p2.json'
    ($p2 | ConvertTo-Json -Depth 12) | Set-Content -LiteralPath $p2Path -Encoding UTF8

    $inst2 = Resolve-AgInstall -Profile (Import-AgProfile -Path $p2Path)
    Assert-True -Condition ($inst2.Found) -Name 'T9 finds app in a custom install dir'
    Assert-True -Condition ($inst2.LanguageServerPath -like '*resources\bin\language_server.exe') -Name 'T9 resolves language server from candidate list' -Detail ([string]$inst2.LanguageServerPath)
}
finally {
    if (Test-Path -LiteralPath $tmp) {
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ''
Write-Host ('Result: ' + $script:Passed + ' passed, ' + $script:Failed + ' failed') -ForegroundColor $(if ($script:Failed -eq 0) { 'Green' } else { 'Red' })
if ($script:Failed -gt 0) {
    Write-Host 'Failures:' -ForegroundColor Red
    foreach ($f in $script:Failures) { Write-Host ('  - ' + $f) -ForegroundColor Red }
    exit 1
}
Write-Host ''
exit 0
