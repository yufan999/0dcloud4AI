<#
.SYNOPSIS
    0dcloud4AI core module.

.DESCRIPTION
    Discovery, planning, artifact generation, settings patching, verification and
    rollback for routing a desktop AI application through a local HTTP proxy
    without enabling TUN mode.

    Design rules:
      * Every function is read-only unless its name starts with Invoke/Set.
      * Nothing here touches the firewall, registry, or network. Generated
        firewall/relay scripts are written to disk for manual review only.
      * Source is ASCII only. Windows PowerShell 5.1 misreads BOM-less UTF-8
        script files, so localized text lives in references/, not here.

.NOTES
    Target host: Windows 10/11 x64, Windows PowerShell 5.1.
#>

# ---------------------------------------------------------------------------
# Utilities
# ---------------------------------------------------------------------------

function Get-AgProp {
    <# Safe property read; returns default when the property is missing or null. #>
    param($Object, [string]$Name, $Default = $null)

    if ($null -eq $Object) { return $Default }
    $prop = $Object.PSObject.Properties[$Name]
    if ($null -eq $prop -or $null -eq $prop.Value) { return $Default }
    return $prop.Value
}

function Expand-AgPath {
    <# Expands %VARS% and ~ in a configured path. #>
    param([Parameter(Mandatory)][string]$Path)

    $expanded = [Environment]::ExpandEnvironmentVariables($Path)
    if ($expanded.StartsWith('~')) {
        $expanded = Join-Path $env:USERPROFILE $expanded.Substring(1).TrimStart('\', '/')
    }
    return $expanded
}

function Write-AgFile {
    <# Writes text with an explicit encoding. Never emits a BOM unless asked. #>
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Content,
        [switch]$Ascii
    )

    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }

    if ($Ascii) {
        $enc = New-Object System.Text.ASCIIEncoding
    } else {
        $enc = New-Object System.Text.UTF8Encoding($false)
    }
    [System.IO.File]::WriteAllText($Path, $Content, $enc)
}

# ---------------------------------------------------------------------------
# Profile
# ---------------------------------------------------------------------------

function Import-AgProfile {
    <# Loads and validates a profile JSON file. #>
    param([Parameter(Mandatory)][string]$Path)

    $resolved = Expand-AgPath -Path $Path
    if (-not (Test-Path -LiteralPath $resolved)) {
        throw "Profile not found: $resolved"
    }

    $raw = Get-Content -LiteralPath $resolved -Raw -Encoding UTF8
    if ([string]::IsNullOrWhiteSpace($raw)) {
        throw "Profile is empty: $resolved"
    }

    try {
        $profile = $raw | ConvertFrom-Json
    } catch {
        throw "Profile is not valid JSON: $($_.Exception.Message)"
    }

    Assert-AgProfile -Profile $profile | Out-Null
    return $profile
}

function Assert-AgProfile {
    <# Throws with a per-field list when the profile is unusable. #>
    param([Parameter(Mandatory)]$Profile)

    $errors = New-Object System.Collections.Generic.List[string]

    if ($null -eq (Get-AgProp -Object $Profile -Name 'schemaVersion')) {
        $errors.Add('schemaVersion is required')
    }

    $proxy = Get-AgProp -Object $Profile -Name 'proxy'
    if ($null -eq $proxy) {
        $errors.Add('proxy section is required')
    } else {
        $port = 0
        $portText = [string](Get-AgProp -Object $proxy -Name 'port' -Default '')
        if (-not [int]::TryParse($portText, [ref]$port)) {
            $errors.Add("proxy.port must be an integer, got '$portText'")
        } elseif ($port -lt 1 -or $port -gt 65535) {
            $errors.Add("proxy.port out of range: $port")
        }

        $host_ = [string](Get-AgProp -Object $proxy -Name 'host' -Default '')
        if ([string]::IsNullOrWhiteSpace($host_)) {
            $errors.Add('proxy.host is required')
        }

        $url = [string](Get-AgProp -Object $proxy -Name 'url' -Default '')
        if ($url -notmatch '^(https?|socks5)://') {
            $errors.Add("proxy.url must start with http://, https:// or socks5://, got '$url'")
        }
    }

    $app = Get-AgProp -Object $Profile -Name 'app'
    if ($null -eq $app) {
        $errors.Add('app section is required')
    } else {
        $variants = @(Get-AgProp -Object $app -Name 'variants')
        if ($variants.Count -lt 1) {
            $errors.Add('app.variants must contain at least one entry')
        }
        foreach ($v in $variants) {
            if ([string]::IsNullOrWhiteSpace([string](Get-AgProp -Object $v -Name 'installDir'))) {
                $errors.Add("app.variants[$([array]::IndexOf($variants, $v))].installDir is required")
            }
        }
        $procs = @(Get-AgProp -Object $app -Name 'processes')
        if ($procs.Count -lt 1) {
            $errors.Add('app.processes must list at least one executable name')
        }
    }

    $domains = @(Get-AgProp -Object $Profile -Name 'domains')
    if ($domains.Count -lt 1) {
        $errors.Add('domains must contain at least one suffix')
    }

    if ($errors.Count -gt 0) {
        throw ("Profile validation failed:" + [Environment]::NewLine + ' - ' + ($errors -join ([Environment]::NewLine + ' - ')))
    }
    return $true
}

# ---------------------------------------------------------------------------
# Discovery
# ---------------------------------------------------------------------------

function Resolve-AgInstall {
    <# Locates the app's install dir, executables, settings file and log dir. #>
    param([Parameter(Mandatory)]$Profile)

    $app = Get-AgProp -Object $Profile -Name 'app'
    $result = [pscustomobject]@{
        Found              = $false
        VariantId          = $null
        DisplayName        = $null
        InstallDir         = $null
        ExePath            = $null
        LanguageServerPath = $null
        CliPath            = $null
        SettingsPath       = $null
        SettingsDir        = $null
        LogDir             = $null
        Notes              = @()
    }

    $variants = @(Get-AgProp -Object $app -Name 'variants')
    foreach ($variant in $variants) {
        $dir = Expand-AgPath -Path ([string](Get-AgProp -Object $variant -Name 'installDir'))
        $exeName = [string](Get-AgProp -Object $variant -Name 'exe' -Default 'Antigravity.exe')
        $exePath = Join-Path $dir $exeName

        if (-not (Test-Path -LiteralPath $exePath)) {
            # Apps with versioned install dirs (app-<version>\App.exe) need a glob fallback,
            # otherwise every update silently breaks the launcher.
            $patterns = New-Object System.Collections.Generic.List[string]
            foreach ($p in @(Get-AgProp -Object $variant -Name 'exeCandidates' -Default @())) {
                if ($p) { $patterns.Add([string]$p) }
            }
            foreach ($p in @(Get-AgProp -Object $app -Name 'exeCandidates' -Default @())) {
                if ($p -and -not $patterns.Contains([string]$p)) { $patterns.Add([string]$p) }
            }
            foreach ($pattern in $patterns) {
                $hit = @(Get-Item -Path (Join-Path $dir $pattern) -ErrorAction SilentlyContinue |
                    Sort-Object LastWriteTime -Descending)
                if ($hit.Count -gt 0) {
                    $exePath = $hit[0].FullName
                    $result.Notes += "main executable resolved by pattern: $($hit[0].FullName)"
                    break
                }
            }
        }

        if (-not (Test-Path -LiteralPath $exePath)) { continue }

        $result.Found       = $true
        $result.VariantId   = [string](Get-AgProp -Object $variant -Name 'id')
        $result.DisplayName = [string](Get-AgProp -Object $variant -Name 'displayName')
        $result.InstallDir  = $dir
        $result.ExePath     = $exePath

        $lsCandidates = New-Object System.Collections.Generic.List[string]
        $singleRel = [string](Get-AgProp -Object $app -Name 'languageServerRelative' -Default '')
        if ($singleRel) { $lsCandidates.Add($singleRel) }
        foreach ($rel in @(Get-AgProp -Object $app -Name 'languageServerRelatives' -Default @())) {
            if ($rel -and -not $lsCandidates.Contains([string]$rel)) { $lsCandidates.Add([string]$rel) }
        }

        foreach ($rel in $lsCandidates) {
            $lsPath = Join-Path $dir $rel
            if (Test-Path -LiteralPath $lsPath) {
                $result.LanguageServerPath = $lsPath
                break
            }
        }

        if (-not $result.LanguageServerPath) {
            # Last resort: shallow recursive search, bounded to keep the plan fast.
            $pattern = [string](Get-AgProp -Object $app -Name 'languageServerPattern' -Default 'language_server*.exe')
            $hits = @(Get-ChildItem -LiteralPath $dir -Filter $pattern -Recurse -File -ErrorAction SilentlyContinue |
                Sort-Object { $_.FullName.Length } | Select-Object -First 1)
            if ($hits.Count -gt 0) {
                $result.LanguageServerPath = $hits[0].FullName
                $result.Notes += "language server resolved by pattern search: $($hits[0].FullName)"
            } else {
                if ($lsCandidates.Count -gt 0) {
                    $tried = @()
                    foreach ($rel in $lsCandidates) { $tried += (Join-Path $dir $rel) }
                    $result.Notes += ('language server not found. Tried: ' + ($tried -join '; '))
                }
            }
        }

        $cliRel = [string](Get-AgProp -Object $app -Name 'cliRelative' -Default '')
        if ($cliRel) {
            $cliPath = Join-Path $dir $cliRel
            if (Test-Path -LiteralPath $cliPath) { $result.CliPath = $cliPath }
        }

        $settingsRel = [string](Get-AgProp -Object $variant -Name 'settingsRelative' -Default 'User\settings.json')
        $settingsDirRaw = [string](Get-AgProp -Object $variant -Name 'settingsDir' -Default '')
        $settingsDir = ''
        if ($settingsDirRaw) { $settingsDir = Expand-AgPath -Path $settingsDirRaw }
        $result.SettingsDir = $settingsDir
        if ($settingsDir -and $settingsRel) {
            $result.SettingsPath = Join-Path $settingsDir $settingsRel
        } else {
            $result.SettingsPath = $null
            $result.Notes += 'no proxy-aware settings.json for this app; the launcher is the only lever.'
        }
        if ($settingsDir) { $result.LogDir = Join-Path $settingsDir 'logs' }
        $logOverride = [string](Get-AgProp -Object $variant -Name 'logDir' -Default '')
        if ($logOverride) { $result.LogDir = Expand-AgPath -Path $logOverride }

        if ($settingsDir -and -not (Test-Path -LiteralPath $settingsDir)) {
            $result.Notes += "settings dir does not exist yet (app may never have been launched): $settingsDir"
        }
        if ($result.LogDir -and -not (Test-Path -LiteralPath $result.LogDir)) {
            $result.Notes += "log dir does not exist yet: $($result.LogDir)"
        }
        return $result
    }

    $tried = @()
    foreach ($variant in $variants) {
        $tried += (Expand-AgPath -Path ([string](Get-AgProp -Object $variant -Name 'installDir')))
    }
    $result.Notes += ('No variant matched. Searched: ' + ($tried -join '; '))
    $result.Notes += 'Set app.variants[].installDir, or pass -ExePath to override.'
    return $result
}

# ---------------------------------------------------------------------------
# Plan
# ---------------------------------------------------------------------------

function New-AgPlan {
    <# Builds the ordered action list. Never has side effects. #>
    param(
        [Parameter(Mandatory)]$Profile,
        [Parameter(Mandatory)]$Install,
        [Parameter(Mandatory)][string]$OutDir
    )

    $steps = New-Object System.Collections.Generic.List[object]
    $proxyUrl = [string](Get-AgProp -Object $Profile.proxy -Name 'url')
    $appCfg = Get-AgProp -Object $Profile -Name 'app'
    $appId = [string](Get-AgProp -Object $appCfg -Name 'id' -Default 'app')
    $strategy = [string](Get-AgProp -Object $appCfg -Name 'proxyStrategy' -Default 'envvars')
    $launcher = Get-AgProp -Object $Profile -Name 'launcher'
    $settingsCfg = Get-AgProp -Object $Profile -Name 'settingsPatch'
    $relay = Get-AgProp -Object $Profile -Name 'localRelay'
    $fw = Get-AgProp -Object $Profile -Name 'firewall'

    $steps.Add([pscustomobject]@{
        Id = 'P1'; Kind = 'Discover'; Title = 'Resolve install path'
        Enabled = $true; RequiresAdmin = $false; Artifact = '-'
        Detail = $(if ($Install.Found) { $Install.ExePath } else { 'NOT FOUND - see notes' })
    })

    $launcherName = [string](Get-AgProp -Object $launcher -Name 'fileName' -Default ('start-' + $appId + '.bat'))
    $launcherDetail = "HTTP_PROXY/HTTPS_PROXY -> $proxyUrl (per-process, no registry write)"
    if ($strategy -eq 'chromium') {
        $launcherDetail = "Chromium --proxy-server=$proxyUrl + bypass list (this app's network stack ignores env vars)"
    }
    if ($strategy -eq 'system') {
        $launcherDetail = 'No proxy switches: this app refuses --proxy-server. Proxy must come from the system proxy or a per-app driver.'
    }
    $steps.Add([pscustomobject]@{
        Id = 'P2'; Kind = 'File'; Title = 'Generate launcher'
        Enabled = $Install.Found; RequiresAdmin = $false; Artifact = (Join-Path $OutDir $launcherName)
        Detail = $launcherDetail
    })

    $settingsEnabled = [bool](Get-AgProp -Object $settingsCfg -Name 'enabled' -Default $true)
    $settingsDetail = 'Adds http.proxy / http.proxySupport / http.proxyStrictSSL / http.noProxy; keeps existing keys'
    if (-not $settingsEnabled) {
        $settingsDetail = 'Disabled in this profile: the app has no proxy-aware settings.json, the launcher covers it instead.'
    }
    $steps.Add([pscustomobject]@{
        Id = 'P3'; Kind = 'Config'; Title = 'Patch app settings.json (backup first)'
        Enabled = ($settingsEnabled -and $Install.Found); RequiresAdmin = $false; Artifact = $Install.SettingsPath
        Detail = $settingsDetail
    })

    $clashCfg = Get-AgProp -Object $Profile -Name 'clash'
    $groupName = [string](Get-AgProp -Object $clashCfg -Name 'proxyGroup' -Default '')
    $groupConfirmed = [bool](Get-AgProp -Object $clashCfg -Name 'proxyGroupConfirmed' -Default $false)
    $ruleDetail = 'Four DOMAIN-SUFFIX entries; paste above the MATCH rule in 0dcloud'
    if (-not $groupConfirmed -or $groupName -eq 'PROXY_GROUP_NAME') {
        $ruleDetail = 'WARNING: proxy group is still the placeholder. Replace PROXY_GROUP_NAME before pasting, or Clash silently drops these rules.'
    }

    $steps.Add([pscustomobject]@{
        Id = 'P4'; Kind = 'File'; Title = 'Generate Clash domain rules'
        Enabled = $true; RequiresAdmin = $false; Artifact = (Join-Path $OutDir ('clash-rules-' + $appId + '.yaml'))
        Detail = $ruleDetail
    })

    $relayEnabled = [bool](Get-AgProp -Object $relay -Name 'enabled' -Default $false)
    $steps.Add([pscustomobject]@{
        Id = 'P5'; Kind = 'File'; Title = 'Generate sing-box local relay config'
        Enabled = $relayEnabled; RequiresAdmin = $false; Artifact = (Join-Path $OutDir ('singbox-relay-' + $appId + '.json'))
        Detail = 'Optional second hop: app -> 127.0.0.1:20808 -> 0dcloud. Not started by this toolkit.'
    })

    $fwEnabled = [bool](Get-AgProp -Object $fw -Name 'enabled' -Default $false)
    $steps.Add([pscustomobject]@{
        Id = 'P6'; Kind = 'File'; Title = 'Generate fail-closed firewall script'
        Enabled = $fwEnabled; RequiresAdmin = $true; Artifact = (Join-Path $OutDir ('apply-firewall-' + $appId + '.ps1'))
        Detail = 'Generated only. Review, then run elevated. Supports -Remove to undo.'
    })

    return $steps
}

# ---------------------------------------------------------------------------
# Artifact builders
# ---------------------------------------------------------------------------

function New-AgLauncherText {
    <# Batch launcher for one process tree. Env vars always; Chromium switches when the
       app's network stack ignores env vars (proxyStrategy = chromium). #>
    param([Parameter(Mandatory)]$Profile, [Parameter(Mandatory)]$Install)

    $proxyUrl   = [string](Get-AgProp -Object $Profile.proxy -Name 'url')
    $bypassList = @(Get-AgProp -Object $Profile.proxy -Name 'bypass')
    $bypass     = ($bypassList -join ',')
    $launcher   = Get-AgProp -Object $Profile -Name 'launcher'
    $disableQuic = [bool](Get-AgProp -Object $launcher -Name 'disableQuic' -Default $false)
    $appCfg     = Get-AgProp -Object $Profile -Name 'app'
    $strategy   = [string](Get-AgProp -Object $appCfg -Name 'proxyStrategy' -Default 'envvars')

    $tail = ''
    if ($strategy -eq 'chromium') {
        # Chromium's network stack never reads HTTP_PROXY. The proxy has to arrive as a
        # command-line switch. Chromium wants ';' separators and <local> for the bypass list.
        $chromiumBypass = ($bypassList -join ';') + ';<local>'
        $tail += ' --proxy-server="' + $proxyUrl + '"'
        $tail += ' --proxy-bypass-list="' + $chromiumBypass + '"'
    }
    # strategy 'system': the app rejects --proxy-server outright, so pass nothing.
    # The proxy must be provided by the Windows system proxy or a per-app driver.
    if ($disableQuic) { $tail += ' --disable-quic' }
    foreach ($extra in @(Get-AgProp -Object $launcher -Name 'extraArgs' -Default @())) {
        if ($extra) { $tail += ' ' + [string]$extra }
    }

    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('@echo off')
    $lines.Add('setlocal')
    $lines.Add('rem Generated by 0dcloud4AI. Re-run scripts\Invoke-Apply.ps1 instead of editing this file.')
    if ($strategy -eq 'chromium') {
        $lines.Add('rem This app is Chromium-based: env vars alone do nothing, the switches below do the work.')
    }
    $lines.Add('set "HTTP_PROXY=' + $proxyUrl + '"')
    $lines.Add('set "HTTPS_PROXY=' + $proxyUrl + '"')
    $lines.Add('set "http_proxy=' + $proxyUrl + '"')
    $lines.Add('set "https_proxy=' + $proxyUrl + '"')
    $lines.Add('set "NO_PROXY=' + $bypass + '"')
    $lines.Add('set "no_proxy=' + $bypass + '"')
    $lines.Add('start "" "' + $Install.ExePath + '"' + $tail)
    $lines.Add('endlocal')
    return (($lines -join "`r`n") + "`r`n")
}

function New-AgClashRulesText {
    <# YAML fragment for mihomo/Clash rule section. #>
    param([Parameter(Mandatory)]$Profile)

    $clash     = Get-AgProp -Object $Profile -Name 'clash'
    $group     = [string](Get-AgProp -Object $clash -Name 'proxyGroup' -Default 'PROXY')
    $emitProc  = [bool](Get-AgProp -Object $clash -Name 'emitProcessRules' -Default $false)
    $domains   = @(Get-AgProp -Object $Profile -Name 'domains')
    $processes = @(Get-AgProp -Object (Get-AgProp -Object $Profile -Name 'app') -Name 'processes')

    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('# Generated by 0dcloud4AI. Paste these lines ABOVE the final MATCH rule.')
    $lines.Add('# Replace ' + $group + ' with the exact proxy group name shown in 0dcloud (emoji included).')
    $lines.Add('rules:')
    if ($emitProc) {
        $lines.Add('  # PROCESS-NAME requires the mihomo / Clash.Meta core.')
        foreach ($p in $processes) {
            $lines.Add('  - PROCESS-NAME,' + $p + ',' + $group)
        }
    }
    foreach ($d in $domains) {
        $lines.Add('  - DOMAIN-SUFFIX,' + $d + ',' + $group)
    }
    return (($lines -join "`r`n") + "`r`n")
}

function New-AgFirewallScriptText {
    <# Emits a reviewable script; it is never executed by this toolkit. #>
    param([Parameter(Mandatory)]$Profile, [Parameter(Mandatory)]$Install)

    $fw = Get-AgProp -Object $Profile -Name 'firewall'
    $prefix = [string](Get-AgProp -Object $fw -Name 'rulePrefix' -Default '0dcloud4AI')
    $port = [int](Get-AgProp -Object $Profile.proxy -Name 'port' -Default 17891)
    $app = Get-AgProp -Object $Profile -Name 'app'
    $exeNames = @(Get-AgProp -Object $app -Name 'processes')

    $paths = New-Object System.Collections.Generic.List[string]
    if ($Install.ExePath) { $paths.Add($Install.ExePath) }
    if ($Install.LanguageServerPath) { $paths.Add($Install.LanguageServerPath) }
    foreach ($name in $exeNames) {
        $candidate = Get-Command -Name $name -ErrorAction SilentlyContinue
        if ($candidate -and $candidate.Source -and ($paths -notcontains $candidate.Source)) {
            $paths.Add($candidate.Source)
        }
    }

    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('<#')
    $lines.Add('    Generated by 0dcloud4AI - REVIEW BEFORE RUNNING.')
    $lines.Add('    Purpose: fail-closed egress for the listed executables. Only loopback traffic')
    $lines.Add('    to the proxy port stays allowed; everything else is blocked.')
    $lines.Add('    Requires: elevated PowerShell.')
    $lines.Add('    Undo:     .\apply-firewall.ps1 -Remove')
    $lines.Add('#>')
    $lines.Add('param([switch]$Remove)')
    $lines.Add('')
    $lines.Add('$ErrorActionPreference = ''Stop''')
    $lines.Add('if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {')
    $lines.Add('    throw ''This script must run in an elevated PowerShell session.''')
    $lines.Add('}')
    $lines.Add('')
    $lines.Add('$prefix = ''' + $prefix + '''')
    $lines.Add('$proxyPort = ' + $port)
    $quotedTargets = @()
    foreach ($p in $paths) { $quotedTargets += ("'" + $p.Replace("'", "''") + "'") }
    $lines.Add('$targets = @(' + ($quotedTargets -join ', ') + ')')
    $lines.Add('')
    $lines.Add('if ($Remove) {')
    $lines.Add('    Get-NetFirewallRule -DisplayName ($prefix + ''*'') -ErrorAction SilentlyContinue | Remove-NetFirewallRule')
    $lines.Add('    Write-Host ''Removed all ' + $prefix + ' firewall rules.''')
    $lines.Add('    return')
    $lines.Add('}')
    $lines.Add('')
    $lines.Add('foreach ($exe in $targets) {')
    $lines.Add('    if (-not (Test-Path -LiteralPath $exe)) { Write-Warning "Skip missing file: $exe"; continue }')
    $lines.Add('    $tag = $prefix + ''-'' + (Split-Path -Leaf $exe)')
    $lines.Add('    $existing = Get-NetFirewallRule -DisplayName ($tag + ''*'') -ErrorAction SilentlyContinue')
    $lines.Add('    if ($existing) { $existing | Remove-NetFirewallRule }')
    $lines.Add('')
    $lines.Add('    # Allow loopback to the local proxy port only.')
    $lines.Add('    New-NetFirewallRule -DisplayName ($tag + ''-allow-loopback'') -Direction Outbound -Action Allow `')
    $lines.Add('        -Program $exe -Protocol TCP -RemoteAddress 127.0.0.1 -RemotePort $proxyPort | Out-Null')
    $lines.Add('')
    $lines.Add('    # Block every non-loopback IPv4 destination, so a dead proxy fails closed.')
    $lines.Add('    New-NetFirewallRule -DisplayName ($tag + ''-block-internet'') -Direction Outbound -Action Block `')
    $lines.Add('        -Program $exe -Protocol TCP -RemoteAddress ''1.0.0.0-126.255.255.255'',''128.0.0.0-255.255.255.255'' | Out-Null')
    $lines.Add('')
    $lines.Add('    Write-Host ("Applied rules for " + (Split-Path -Leaf $exe))')
    $lines.Add('}')
    $lines.Add('')
    $lines.Add('Write-Host ''Done. Verify with: Get-NetFirewallRule -DisplayName ($prefix + "*")''')
    return (($lines -join "`r`n") + "`r`n")
}

function New-AgRelayConfigText {
    <# sing-box config for an optional local second hop. #>
    param([Parameter(Mandatory)]$Profile)

    $relay = Get-AgProp -Object $Profile -Name 'localRelay'
    $listenHost = [string](Get-AgProp -Object $relay -Name 'listenHost' -Default '127.0.0.1')
    $listenPort = [int](Get-AgProp -Object $relay -Name 'listenPort' -Default 20808)
    $upstream = [string](Get-AgProp -Object $relay -Name 'upstream' -Default 'http://127.0.0.1:17891')

    $uri = [uri]$upstream
    $cfg = [ordered]@{
        log = @{ level = 'warn' }
        inbounds = @(
            @{ type = 'mixed'; tag = 'in'; listen = $listenHost; listen_port = $listenPort }
        )
        outbounds = @(
            @{ type = 'http'; tag = 'upstream'; server = $uri.Host; server_port = $uri.Port }
        )
        route = @{ final = 'upstream' }
    }
    return ($cfg | ConvertTo-Json -Depth 8)
}

# ---------------------------------------------------------------------------
# Settings patch
# ---------------------------------------------------------------------------

function Set-AgProxySettings {
    <# Merges proxy keys into settings.json. Backs up first. Idempotent. #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory)][string]$SettingsPath,
        [Parameter(Mandatory)][string]$ProxyUrl,
        [string[]]$Bypass,
        [string]$ProxySupport = 'override',
        [bool]$StrictSsl = $true
    )

    $settingsPath = Expand-AgPath -Path $SettingsPath
    $ordered = [ordered]@{}
    $backupPath = $null

    if (Test-Path -LiteralPath $settingsPath) {
        $raw = Get-Content -LiteralPath $settingsPath -Raw -Encoding UTF8
        if ($raw -and $raw.Trim().Length -gt 0) {
            try {
                $parsed = $raw | ConvertFrom-Json
            } catch {
                throw "Refusing to patch: existing settings.json is not valid JSON. $($_.Exception.Message)"
            }
            foreach ($prop in $parsed.PSObject.Properties) {
                $ordered[$prop.Name] = $prop.Value
            }
        }
        $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
        $backupPath = Join-Path (Split-Path -Parent $settingsPath) ('settings.json.bak-' + $stamp)
        if ($PSCmdlet.ShouldProcess($backupPath, 'Back up settings.json')) {
            Copy-Item -LiteralPath $settingsPath -Destination $backupPath -Force
        }
    }

    $ordered['http.proxy'] = $ProxyUrl
    $ordered['http.proxySupport'] = $ProxySupport
    if (-not $ordered.Contains('http.proxyStrictSSL')) {
        $ordered['http.proxyStrictSSL'] = $StrictSsl
    }
    if ($Bypass -and $Bypass.Count -gt 0) {
        $ordered['http.noProxy'] = @($Bypass)
    }

    $json = $ordered | ConvertTo-Json -Depth 12
    if ($PSCmdlet.ShouldProcess($settingsPath, 'Write proxy settings')) {
        Write-AgFile -Path $settingsPath -Content $json
    }
    return $backupPath
}

# ---------------------------------------------------------------------------
# Apply
# ---------------------------------------------------------------------------

function Invoke-AgApply {
    <# Generates artifacts and patches settings. Never touches firewall/relay runtime. #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory)]$Profile,
        [Parameter(Mandatory)]$Install,
        [Parameter(Mandatory)][string]$OutDir,
        [switch]$SkipSettings
    )

    $created = New-Object System.Collections.Generic.List[object]
    $proxyUrl = [string](Get-AgProp -Object $Profile.proxy -Name 'url')
    $bypass = @(Get-AgProp -Object $Profile.proxy -Name 'bypass')

    $artifacts = New-Object System.Collections.Generic.List[object]
    $appId = [string](Get-AgProp -Object (Get-AgProp -Object $Profile -Name 'app') -Name 'id' -Default 'app')

    if ($Install.Found) {
        $launcherName = [string](Get-AgProp -Object (Get-AgProp -Object $Profile -Name 'launcher') -Name 'fileName' -Default ('start-' + $appId + '.bat'))
        $artifacts.Add([pscustomobject]@{
            Name = $launcherName; Ascii = $true
            Content = (New-AgLauncherText -Profile $Profile -Install $Install)
        })
    }

    $artifacts.Add([pscustomobject]@{
        Name = ('clash-rules-' + $appId + '.yaml'); Ascii = $false
        Content = (New-AgClashRulesText -Profile $Profile)
    })

    if ([bool](Get-AgProp -Object (Get-AgProp -Object $Profile -Name 'localRelay') -Name 'enabled' -Default $false)) {
        $artifacts.Add([pscustomobject]@{
            Name = ('singbox-relay-' + $appId + '.json'); Ascii = $false
            Content = (New-AgRelayConfigText -Profile $Profile)
        })
    }

    if ([bool](Get-AgProp -Object (Get-AgProp -Object $Profile -Name 'firewall') -Name 'enabled' -Default $false)) {
        $artifacts.Add([pscustomobject]@{
            Name = ('apply-firewall-' + $appId + '.ps1'); Ascii = $false
            Content = (New-AgFirewallScriptText -Profile $Profile -Install $Install)
        })
    }

    foreach ($artifact in $artifacts) {
        $path = Join-Path $OutDir $artifact.Name
        if ($PSCmdlet.ShouldProcess($path, 'Write artifact')) {
            Write-AgFile -Path $path -Content $artifact.Content -Ascii:$artifact.Ascii
            $created.Add([pscustomobject]@{ Path = $path; Kind = 'File' })
        }
    }

    if (-not $SkipSettings -and $Install.Found) {
        $settingsCfg = Get-AgProp -Object $Profile -Name 'settingsPatch'
        if ([bool](Get-AgProp -Object $settingsCfg -Name 'enabled' -Default $true)) {
            $support = [string](Get-AgProp -Object $settingsCfg -Name 'proxySupport' -Default 'override')
            $strict = [bool](Get-AgProp -Object $settingsCfg -Name 'strictSsl' -Default $true)
            $existedBefore = Test-Path -LiteralPath $Install.SettingsPath
            $backup = $null
            if ($PSCmdlet.ShouldProcess($Install.SettingsPath, 'Patch proxy settings')) {
                $backup = Set-AgProxySettings -SettingsPath $Install.SettingsPath -ProxyUrl $proxyUrl `
                    -Bypass $bypass -ProxySupport $support -StrictSsl $strict -Confirm:$false
            }
            if ($backup) {
                $created.Add([pscustomobject]@{ Path = $Install.SettingsPath; Kind = 'Config' })
                $created.Add([pscustomobject]@{ Path = $backup; Kind = 'Backup' })
            } elseif (-not $existedBefore -and (Test-Path -LiteralPath $Install.SettingsPath)) {
                # The file did not exist, so there is no backup to restore:
                # record it as a plain artifact so rollback removes what we created.
                $created.Add([pscustomobject]@{ Path = $Install.SettingsPath; Kind = 'File' })
            }
        }
    }

    $warnings = New-Object System.Collections.Generic.List[string]
    $clashCfg = Get-AgProp -Object $Profile -Name 'clash'
    if (-not [bool](Get-AgProp -Object $clashCfg -Name 'proxyGroupConfirmed' -Default $false)) {
        $warnings.Add('clash-rules-' + $appId + '.yaml still contains PROXY_GROUP_NAME. Replace it with the real proxy group name from 0dcloud, otherwise the rules are silently ignored.')
    }
    if (-not $Install.Found) {
        $warnings.Add('Application not found on this machine; the launcher and the settings patch were skipped.')
    }

    $manifestPath = Join-Path $OutDir ('manifest-' + $appId + '.json')
    $manifest = [pscustomobject]@{
        generatedAt = (Get-Date).ToString('o')
        app         = $appId
        proxyUrl    = $proxyUrl
        items       = $created.ToArray()
        warnings    = $warnings.ToArray()
    }
    Write-AgFile -Path $manifestPath -Content ($manifest | ConvertTo-Json -Depth 6)
    return $manifest
}

# ---------------------------------------------------------------------------
# Verification
# ---------------------------------------------------------------------------

function Test-AgPortListening {
    param([Parameter(Mandatory)][int]$Port)

    try {
        $conns = @(Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction Stop)
    } catch {
        # Locale-independent: the CIM "no matching instance" case shows up as a
        # NotFound error id, so avoid matching localized message text here.
        if ($_.FullyQualifiedErrorId -match 'NotFound|NoMatching') {
            return [pscustomobject]@{
                Status = 'Fail'
                Detail = "Port $Port is not listening. Start the proxy client and confirm its local port."
            }
        }
        return [pscustomobject]@{ Status = 'Fail'; Detail = "Port $Port check failed: $($_.Exception.Message)" }
    }
    if ($conns.Count -eq 0) {
        return [pscustomobject]@{ Status = 'Fail'; Detail = "Port $Port is not listening." }
    }

    $owners = @($conns | Select-Object -ExpandProperty OwningProcess -Unique)
    $names = @()
    foreach ($owner in $owners) {
        $proc = Get-Process -Id $owner -ErrorAction SilentlyContinue
        if ($proc) { $names += $proc.ProcessName }
    }
    $detail = "Listening on $Port; process: " + (($names -join ', ') -replace '^$', 'unknown')
    return [pscustomobject]@{ Status = 'Pass'; Detail = $detail }
}

function Test-AgProcessRunning {
    param([string[]]$ProcessNames)

    $running = @()
    foreach ($name in $ProcessNames) {
        $bare = [System.IO.Path]::GetFileNameWithoutExtension($name)
        $proc = Get-Process -Name $bare -ErrorAction SilentlyContinue
        if ($proc) { $running += $bare }
    }
    if ($running.Count -eq 0) {
        return [pscustomobject]@{ Status = 'Skip'; Detail = 'App is not running; start it via the generated launcher first.' }
    }
    return [pscustomobject]@{ Status = 'Pass'; Detail = 'Running: ' + ($running -join ', ') }
}

function Test-AgSettingsProxy {
    param([Parameter(Mandatory)][string]$SettingsPath, [Parameter(Mandatory)][string]$ProxyUrl)

    $path = Expand-AgPath -Path $SettingsPath
    if (-not (Test-Path -LiteralPath $path)) {
        return [pscustomobject]@{ Status = 'Skip'; Detail = "settings.json not found: $path" }
    }
    try {
        $cfg = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
    } catch {
        return [pscustomobject]@{ Status = 'Fail'; Detail = 'settings.json is not valid JSON.' }
    }

    $actual = [string](Get-AgProp -Object $cfg -Name 'http.proxy' -Default '')
    if ($actual -eq $ProxyUrl) {
        return [pscustomobject]@{ Status = 'Pass'; Detail = "http.proxy = $actual" }
    }
    if ([string]::IsNullOrWhiteSpace($actual)) {
        return [pscustomobject]@{ Status = 'Fail'; Detail = 'http.proxy is not set.' }
    }
    return [pscustomobject]@{ Status = 'Fail'; Detail = "http.proxy = $actual (expected $ProxyUrl)" }
}

function Test-AgProxyReachability {
    param([Parameter(Mandatory)][string]$ProxyUrl, [int]$TimeoutSeconds = 8)

    try {
        $req = [System.Net.HttpWebRequest]::Create('https://oauth2.googleapis.com/token')
        $req.Proxy = New-Object System.Net.WebProxy($ProxyUrl)
        $req.Method = 'HEAD'
        $req.Timeout = $TimeoutSeconds * 1000
        $req.AllowAutoRedirect = $false
        $resp = $req.GetResponse()
        $code = [int]$resp.StatusCode
        $resp.Close()
        return [pscustomobject]@{ Status = 'Pass'; Detail = "Proxy responded with HTTP $code (any status means the tunnel works)." }
    } catch [System.Net.WebException] {
        $status = $null
        if ($_.Exception.Response) { $status = [int]$_.Exception.Response.StatusCode }
        if ($status) {
            return [pscustomobject]@{ Status = 'Pass'; Detail = "Proxy responded with HTTP $status." }
        }
        return [pscustomobject]@{ Status = 'Fail'; Detail = ('Request failed: ' + $_.Exception.Message) }
    } catch {
        return [pscustomobject]@{ Status = 'Fail'; Detail = $_.Exception.Message }
    }
}

function Test-AgLogKeywords {
    param([Parameter(Mandatory)][string]$LogDir, [int]$Tail = 400)

    if (-not (Test-Path -LiteralPath $LogDir)) {
        return [pscustomobject]@{ Status = 'Skip'; Detail = "log dir not found: $LogDir" }
    }
    $files = @(Get-ChildItem -LiteralPath $LogDir -Filter '*.log' -ErrorAction SilentlyContinue)
    if ($files.Count -eq 0) {
        return [pscustomobject]@{ Status = 'Skip'; Detail = 'No .log files yet.' }
    }

    $text = ''
    foreach ($f in $files) {
        $text += ((Get-Content -LiteralPath $f.FullName -Tail $Tail -ErrorAction SilentlyContinue) -join [Environment]::NewLine)
    }

    $rules = @(
        @{ Pattern = 'proxyconnect';   Hint = 'Reached the proxy but the connection was refused: check 0dcloud is running and the port is 17891.' },
        @{ Pattern = 'i/o timeout';    Hint = 'Direct connection attempt: env vars were not inherited by this process.' },
        @{ Pattern = 'connection refused'; Hint = 'Nothing listening on the proxy port, or the listening address is IPv6-only.' },
        @{ Pattern = 'not available in your (country|region)|location is not supported|unsupported_country|ineligible_region'; Hint = 'Region check failed: switch to a non-HK node.' },
        @{ Pattern = 'x509|certificate verify failed|certificate has expired'; Hint = 'TLS trust problem: check system clock and any TLS-inspecting security software.' }
    )

    $hits = @()
    foreach ($r in $rules) {
        if ($text -match $r.Pattern) { $hits += $r.Hint }
    }
    if ($hits.Count -eq 0) {
        return [pscustomobject]@{ Status = 'Pass'; Detail = 'No known failure signatures in the last ' + $Tail + ' lines.' }
    }
    return [pscustomobject]@{ Status = 'Fail'; Detail = (($hits | Select-Object -Unique) -join ' | ') }
}

function Invoke-AgVerify {
    <# Runs V1-V7. Only V3 (code) touches the network, and only when -IncludeNetwork is set. #>
    param(
        [Parameter(Mandatory)]$Profile,
        [Parameter(Mandatory)]$Install,
        [switch]$IncludeNetwork
    )

    $rows = New-Object System.Collections.Generic.List[object]
    $proxyUrl = [string](Get-AgProp -Object $Profile.proxy -Name 'url')
    $port = [int](Get-AgProp -Object $Profile.proxy -Name 'port' -Default 17891)
    $procs = @(Get-AgProp -Object (Get-AgProp -Object $Profile -Name 'app') -Name 'processes')
    $strategy = [string](Get-AgProp -Object (Get-AgProp -Object $Profile -Name 'app') -Name 'proxyStrategy' -Default 'envvars')
    $tail = [int](Get-AgProp -Object (Get-AgProp -Object $Profile -Name 'verify') -Name 'logTailLines' -Default 400)
    $timeout = [int](Get-AgProp -Object (Get-AgProp -Object $Profile -Name 'verify') -Name 'timeoutSeconds' -Default 8)

    $v1 = Test-AgPortListening -Port $port
    $rows.Add([pscustomobject]@{ Id = 'V1'; Name = 'Proxy port listening'; Status = $v1.Status; Detail = $v1.Detail })

    if ($IncludeNetwork) {
        $v2 = Test-AgProxyReachability -ProxyUrl $proxyUrl -TimeoutSeconds $timeout
        $rows.Add([pscustomobject]@{ Id = 'V2'; Name = 'Proxy tunnel reachable'; Status = $v2.Status; Detail = $v2.Detail })
    } else {
        $rows.Add([pscustomobject]@{ Id = 'V2'; Name = 'Proxy tunnel reachable'; Status = 'Skip'; Detail = 'Re-run with -IncludeNetwork to test the tunnel.' })
    }

    $v3 = Test-AgProcessRunning -ProcessNames $procs
    $rows.Add([pscustomobject]@{ Id = 'V3'; Name = 'App processes running'; Status = $v3.Status; Detail = $v3.Detail })

    # Chromium apps only honour the proxy when the switch reached the real process.
    # A launcher stub that re-spawns the app can drop the arguments silently.
    if ($strategy -eq 'chromium') {
        $exeName = ''
        if ($Install.ExePath) { $exeName = Split-Path -Leaf $Install.ExePath }
        $v8 = [pscustomobject]@{
            Id = 'V8'; Name = 'Chromium proxy switch on the process'; Status = 'Skip'
            Detail = 'App not running.'
        }
        if ($exeName) {
            $filter = "Name='" + $exeName + "'"
            $procList = @(Get-CimInstance Win32_Process -Filter $filter -ErrorAction SilentlyContinue)
            if ($procList.Count -gt 0) {
                $withSwitch = @($procList | Where-Object { $_.CommandLine -and $_.CommandLine -match '--proxy-server' })
                if ($withSwitch.Count -gt 0) {
                    $v8.Status = 'Pass'
                    $v8.Detail = 'Command line carries --proxy-server (launcher arguments survived).'
                } else {
                    $v8.Status = 'Fail'
                    $v8.Detail = 'Process has no --proxy-server. The stub dropped the arguments: point app.variants[].exe at the versioned exe under app-<version>\.'
                }
            }
        }
        $rows.Add($v8)
    } elseif ($strategy -eq 'system') {
        # This app rejects network-override switches, so the only non-driver path is the
        # Windows system proxy. That is machine-wide: say so instead of implying isolation.
        $v8 = [pscustomobject]@{
            Id = 'V8'; Name = 'System proxy points at the proxy'; Status = 'Fail'
            Detail = 'System proxy is off. This app rejects --proxy-server, so enable the system proxy or use a per-app driver.'
        }
        $inetPath = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
        $inet = Get-ItemProperty -Path $inetPath -ErrorAction SilentlyContinue
        if ($inet) {
            $enabled = [int]$inet.ProxyEnable
            $server = [string]$inet.ProxyServer
            if ($enabled -eq 1 -and $server -and $server -match ([string]$port)) {
                $v8.Status = 'Pass'
                $v8.Detail = "System proxy = $server. Note: this is machine-wide, not per-app isolation."
            } elseif ($enabled -eq 1) {
                $v8.Status = 'Fail'
                $v8.Detail = "System proxy is on but points at '$server', expected port $port."
            }
        }
        $rows.Add($v8)
    }

    if ($Install.SettingsPath) {
        $v4 = Test-AgSettingsProxy -SettingsPath $Install.SettingsPath -ProxyUrl $proxyUrl
        $rows.Add([pscustomobject]@{ Id = 'V4'; Name = 'settings.json carries http.proxy'; Status = $v4.Status; Detail = $v4.Detail })
    } else {
        $rows.Add([pscustomobject]@{ Id = 'V4'; Name = 'settings.json carries http.proxy'; Status = 'Skip'; Detail = 'Settings path unknown.' })
    }

    $lsName = 'language_server'
    if ($Install.LanguageServerPath) { $lsName = Split-Path -Leaf $Install.LanguageServerPath }
    if ($strategy -ne 'envvars') {
        $rows.Add([pscustomobject]@{
            Id = 'V5'; Name = 'Child process env inherited'; Status = 'Skip'
            Detail = 'Not applicable: this app is not driven by env vars (see V8).'
        })
    } else {
        $rows.Add([pscustomobject]@{
            Id = 'V5'; Name = 'Child process env inherited'; Status = 'Manual'
            Detail = "In Process Explorer open $lsName > Environment and look for HTTP_PROXY."
        })
    }

    if ($Install.LogDir) {
        $v6 = Test-AgLogKeywords -LogDir $Install.LogDir -Tail $tail
        $rows.Add([pscustomobject]@{ Id = 'V6'; Name = 'Log signature scan'; Status = $v6.Status; Detail = $v6.Detail })
    } else {
        $rows.Add([pscustomobject]@{ Id = 'V6'; Name = 'Log signature scan'; Status = 'Skip'; Detail = 'Log dir unknown.' })
    }

    $rows.Add([pscustomobject]@{
        Id = 'V7'; Name = 'Causal test'; Status = 'Manual'
        Detail = 'Stop 0dcloud, retry a chat: it must fail. If it still works, traffic bypasses the proxy.'
    })

    $failed = @($rows | Where-Object { $_.Status -eq 'Fail' }).Count
    $manual = @($rows | Where-Object { $_.Status -eq 'Manual' }).Count
    $overall = 'Pass'
    if ($failed -gt 0) { $overall = 'Fail' }
    elseif ($manual -gt 0) { $overall = 'NeedsReview' }

    return [pscustomobject]@{ Overall = $overall; Rows = $rows }
}

# ---------------------------------------------------------------------------
# Rollback
# ---------------------------------------------------------------------------

function Invoke-AgRollback {
    <# Deletes artifacts listed in the manifest and restores the newest backup. #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory)][string]$OutDir,
        [string]$ManifestPath
    )

    $removed = New-Object System.Collections.Generic.List[string]
    $restored = New-Object System.Collections.Generic.List[string]
    if (-not $ManifestPath) { $ManifestPath = Join-Path $OutDir 'manifest.json' }
    $manifestPath = $ManifestPath

    if (-not (Test-Path -LiteralPath $manifestPath)) {
        return [pscustomobject]@{ Removed = $removed; Restored = $restored; Note = "No $manifestPath; nothing to roll back." }
    }

    try {
        $manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
    } catch {
        return [pscustomobject]@{ Removed = $removed; Restored = $restored; Note = 'manifest.json is unreadable.' }
    }

    foreach ($item in @($manifest.items)) {
        $path = [string]$item.Path
        if ([string]::IsNullOrWhiteSpace($path)) { continue }

        if ($item.Kind -eq 'Config') {
            $dir = Split-Path -Parent $path
            $backup = Get-ChildItem -LiteralPath $dir -Filter 'settings.json.bak-*' -ErrorAction SilentlyContinue |
                Sort-Object LastWriteTime -Descending | Select-Object -First 1
            if ($backup) {
                if ($PSCmdlet.ShouldProcess($path, 'Restore from backup')) {
                    Copy-Item -LiteralPath $backup.FullName -Destination $path -Force
                    $restored.Add($path)
                }
            }
            continue
        }

        if ($item.Kind -eq 'File' -and (Test-Path -LiteralPath $path)) {
            if ($PSCmdlet.ShouldProcess($path, 'Delete artifact')) {
                Remove-Item -LiteralPath $path -Force
                $removed.Add($path)
            }
        }
    }

    if (Test-Path -LiteralPath $manifestPath) {
        if ($PSCmdlet.ShouldProcess($manifestPath, 'Delete manifest')) {
            Remove-Item -LiteralPath $manifestPath -Force
        }
    }

    return [pscustomobject]@{ Removed = $removed; Restored = $restored; Note = 'Rollback complete.' }
}

Export-ModuleMember -Function *
