# Changelog

All notable changes to this project are documented here.
Format follows Keep a Changelog; versioning follows SemVer.

## [0.1.4] - 2026-12-05

### Changed
- README rewritten around the two supported apps: daily use, first-time deployment, re-run triggers, per-strategy verification, and the validated state.
- `SKILL.md` documents the three `proxyStrategy` values and the app-side switch guard.

### Fixed
- Docs no longer claim the tool never touches the registry: the Gemini autostart entry was removed manually, and Gemini relies on the system proxy being on.

### Verified
- Antigravity: `V1`-`V4`, `V6` pass; proxy tunnel returns HTTP 404 (tunnel works).
- Gemini App: starts normally, `V3` sees all three processes, `V8` confirms the system proxy points at `127.0.0.1:17891`.

## [0.1.3] - 2026-12-05

### Fixed
- Gemini App could not start at all: the app ships a security guard that aborts on any network-override switch. Measured behaviour: `--proxy-server` → `[security] Gemini: refusing to start ... (switch: --proxy-server)`, exit code 1. `--disable-quic` alone is accepted.
- Gemini profile switched to `proxyStrategy: system`; its launcher now carries no proxy switches, only `--disable-quic` and any `launcher.extraArgs`.

### Added
- `proxyStrategy: system` support: plan output explains why no switches are emitted, and `V8` verifies the Windows system proxy instead of a process command line.
- `launcher.extraArgs`, so per-app flags can be added without touching code.

### Changed
- `V5` is skipped for every strategy other than `envvars`.

### Notes
- With `system`, the proxy is machine-wide: per-app isolation for Gemini is not achievable without a process-level driver (Proxifier / ProxyBridge) — an application-side restriction, not a configuration gap.

## [0.1.2] - 2026-12-05

### Added
- Gemini App support (`config\gemini.profile.json`). The app is Chromium-based, so `HTTP_PROXY` alone does nothing; its launcher emits `--proxy-server`, `--proxy-bypass-list` and `--disable-quic` instead.
- `app.proxyStrategy` (`envvars` | `chromium`) selects the launcher shape, and `app.exeCandidates` resolves versioned install dirs such as `app-<version>\Gemini.exe`.
- `variant.logDir` override, so apps that keep logs inside the install directory still get the log signature scan.
- Verification `V8`: reads the running process command line to prove the Chromium switch survived the launcher stub.
- `-App` on all four entry scripts. Artifacts and manifests are namespaced as `<name>-<appId>`.

### Changed
- Generated files renamed to `clash-rules-<appId>.yaml`, `apply-firewall-<appId>.ps1`, `singbox-relay-<appId>.json`, `manifest-<appId>.json`. Re-run Apply to regenerate.

### Notes
- Gemini App's `settings.json` stores only shortcut and UI preferences, so `settingsPatch.enabled` is `false` in its profile. Patching proxy keys there would be inert.
- `V5` (env inheritance) is skipped for Chromium-strategy apps; `V8` covers that path instead.

## [0.1.1] - 2026-12-05

### Added
- `-ProxyGroup` switch on `Invoke-Plan` (preview only) and `Invoke-Apply` (persists to the profile, with a timestamped backup). Removes the manual YAML edit for the proxy group.
- `scripts\Export-Skill.ps1`: dependency-free packaging into `dist\`, with layout and frontmatter checks plus an optional run of the official validator.
- `Group` line in the plan header, marking an unconfirmed placeholder explicitly.

### Fixed
- The port check no longer prints a localized CIM exception; it matches the error id instead, so the message stays readable in any locale.
- `Export-Skill.ps1` no longer trusts the Microsoft Store `python.exe` alias, which resolves but exits with code 9009.

## [0.1.0] - 2026-12-05

### Added
- Profile-driven discovery of Antigravity (Desktop 2.x and IDE 1.2x): install dir, main executable, language server, settings file, log dir.
- Launcher generation with five proxy variables (`HTTP_PROXY`, `HTTPS_PROXY`, `http_proxy`, `https_proxy`, `NO_PROXY` / `no_proxy`) plus `--disable-quic`.
- Idempotent `settings.json` merge with timestamped backup; refuses to patch a file that is not valid JSON.
- Clash / mihomo rule fragment with four `DOMAIN-SUFFIX` entries and optional `PROCESS-NAME` rules.
- Optional fail-closed firewall script (allow loopback to the proxy port, block the remaining IPv4 space) and optional sing-box local relay config. Both are generated only, never executed.
- Seven-step read-only verification (`V1`-`V7`) with log-signature diagnosis.
- Manifest-based rollback that restores the newest settings backup and deletes only what the tool created.
- Self-test suite: 31 assertions, runs entirely in `%TEMP%`, no network, no admin.

### Changed
- Repository layout follows the Agent Skill convention: `scripts/`, `references/`, `assets/`, `SKILL.md`.
- The proxy group name is validated rather than assumed: an unconfirmed placeholder produces a warning in both the plan and the manifest, because Clash drops rules that reference unknown groups without any error.

### Notes
- Source is ASCII only. Windows PowerShell 5.1 reads BOM-less UTF-8 scripts as ANSI, which corrupts non-ASCII comments; localized documentation lives in `references/`.
- Verified on Windows 11 with Windows PowerShell 5.1.22000.2538. Not yet tested on PowerShell 7.
