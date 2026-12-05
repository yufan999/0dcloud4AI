---
name: 0dcloud4ai
description: This skill should be used when routing a Windows desktop AI application (Antigravity Gemini, Claude Desktop, or a similar Electron plus Go-backend app) through a local HTTP proxy without enabling TUN, when such an app hangs at the sign-in page or spins forever on the model list while the browser works, or when per-application proxy isolation with verification and rollback is required. It covers install-path discovery, settings.json patching, per-process environment injection, fail-closed firewall rules, a seven-step verification matrix, and a complete rollback path.
agent_created: true
---

# 0dcloud4AI

Route one desktop AI application's traffic through a local HTTP proxy (default `127.0.0.1:17891`) without TUN, without touching the system proxy, and without affecting other software.

## Why this exists

These apps are not one process. They are three, and each layer reads proxy settings differently:

| Layer | Process | Reads |
|---|---|---|
| Electron shell (window, sign-in page, embedded browser) | `Antigravity.exe` | system proxy, `settings.json` `http.proxy`, `--proxy-server` |
| Language service (the part that actually calls Gemini) | `language_server.exe` (Go) | **only** `HTTP_PROXY` / `HTTPS_PROXY` env vars |
| CLI | `agy.exe` | same, env vars only |

Therefore patching `settings.json` alone gets the sign-in page through and leaves the model list spinning. Both dimensions must be handled:

- **Process dimension** — does this executable hand its request to the proxy port? Solved by env vars, `settings.json`, or a driver.
- **Domain dimension** — once at the proxy, is the request forwarded or treated as DIRECT? Solved by the proxy client's `DOMAIN-SUFFIX` rules.

Neither substitutes for the other.

### Some apps police their own command line

Gemini App aborts on any network-override switch — `--proxy-server` produces `[security] Gemini: refusing to start`, exit code 1. Each profile therefore declares `app.proxyStrategy`:

| Strategy | Launcher shape | Proxy comes from |
|---|---|---|
| `envvars` | five variables; the Go backend reads them | env vars + `settings.json` |
| `chromium` | `--proxy-server` and a bypass list | the switch itself |
| `system` | **no proxy switches at all** (only `--disable-quic`) | the Windows system proxy or a per-app driver |

Check the strategy before blaming the network. A `system` app cannot be isolated per application without a process-level driver, and its verification reads the system proxy rather than a command line.

## Non-negotiable rules

1. Never enable TUN for this workflow. It takes over the whole machine and conflicts with VPNs and VM networking.
2. Never write `HTTP_PROXY` with `setx` or the registry unless the user explicitly accepts losing per-app isolation. Prefer the generated launcher.
3. Always include `127.0.0.1`, `localhost`, `::1` in `NO_PROXY`, otherwise local traffic loops back into the proxy.
4. Never run the generated `apply-firewall.ps1` without showing its contents to the user first. It blocks non-loopback egress and needs elevation.
5. Always read the plan before applying, and always back up `settings.json` before patching.

## Workflow

Run from the skill directory. Every path is relative to it.

```powershell
# 1. Inspect: install path, language server, proxy port, planned actions. Read-only.
powershell -ExecutionPolicy Bypass -File .\scripts\Invoke-Plan.ps1

# 2. Generate the launcher, rules and firewall script, then patch settings.json.
powershell -ExecutionPolicy Bypass -File .\scripts\Invoke-Apply.ps1

# 3. Start the app ONLY through the generated launcher.
.\out\start-antigravity.bat

# 4. Verify. -IncludeNetwork performs one real proxy request.
powershell -ExecutionPolicy Bypass -File .\scripts\Invoke-Verify.ps1 -IncludeNetwork

# 5. Roll back if required.
powershell -ExecutionPolicy Bypass -File .\scripts\Invoke-Rollback.ps1
```

Useful switches: `-ExePath` when auto-discovery fails, `-PlanOnly` to write nothing, `-SkipSettings` to leave the app config untouched, `-IncludeOptional` to also emit the relay config.

## Configuration

Single source: `config\antigravity.profile.json`. The keys that change behaviour:

| Key | Effect |
|---|---|
| `app.variants[].installDir` | Where to look for the app; both product lines are declared |
| `app.languageServerRelatives` | Candidate paths; a pattern search runs as a fallback |
| `app.processes` | Executables that must all be covered by firewall rules |
| `proxy.url` / `port` | The proxy endpoint; switch to `socks5://` only if the client offers nothing else |
| `clash.proxyGroup` | Must be the exact group name from the proxy client, emoji included |
| `firewall.enabled` | Generate the fail-closed script; it is never executed automatically |
| `settingsPatch.enabled` | Patch `settings.json`; a timestamped backup is always written |

## Artifacts

`out\start-*.bat` injects five variables plus `--disable-quic`; `out\clash-rules.yaml` holds the domain rules; `out\apply-firewall.ps1` is the optional fail-closed script; `out\singbox-local-relay.json` is an optional second hop; `out\manifest.json` is the rollback ledger and must not be edited.

## Verification

Seven checks: proxy port listening, tunnel reachable, processes running, `settings.json` effective, child env inherited, log signature scan, and the causal test. The causal test is the only one that proves traffic truly uses the proxy — stop the proxy and the app must fail immediately.

Full criteria and the diagnosis matrix: `references/03-verification.md`.

## Limits

User-mode settings cannot force a process; automatic updaters and non-HTTP sockets may bypass them. Read `references/04-limitations.md` before promising "all traffic" to anyone, and use the firewall layer or a driver when hard enforcement is required.
