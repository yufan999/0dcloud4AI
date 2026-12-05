# 0dcloud4AI 项目草案 v0.1

> 生成时间:2026-12-05
> 状态:草案 + MVP 已落地(见 `README.md` 与 `scripts/`)
> 约束:实现与文档全部随仓库分发,不依赖本机路径。

---

## 1. 项目目标

把"让 AI 桌面应用(首期 Antigravity Gemini)全部流量经 0dcloud 代理出网,且不启用 TUN"这件事,从**一次性手工配置**变成**可审计、可复现、可回滚的工具链**。

三条可度量的成功标准:

1. 一条命令能给出"本机当前状态 + 将要执行的动作"清单,默认零副作用(PlanOnly)。
2. 执行后,Antigravity 的三个进程(`Antigravity.exe`、`language_server_windows_x64.exe`、`agy.exe`)的 HTTP/HTTPS 请求全部经 `127.0.0.1:17891` 出网,其余软件不受影响。
3. 任意时刻可用一条命令回滚到执行前状态,且不丢失用户数据。

## 2. 范围

**包含(In Scope)**

- Windows 10/11 x64,Windows PowerShell 5.1(系统自带,不要求 PowerShell 7)。
- Antigravity 桌面版与 Antigravity IDE 两条产品线的自动识别。
- 代理形式:HTTP(S) CONNECT(端口 17891 为 mixed 或纯 HTTP 时);SOCKS5 仅识别并告警,不做静默降级。
- 三条落地手段:进程环境变量(启动器)、应用内 `settings.json`、可选本地中继 + 防火墙 fail-closed。
- 只读验证 V1–V7,含日志关键字诊断。
- 规则片段生成(Clash / mihomo YAML)。

**不包含(Out of Scope)**

- TUN / 虚拟网卡模式;驱动级流量劫持(DLL 注入、WFP 驱动)。
- 下载、安装、升级 sing-box 或任何第三方二进制。
- 修改注册表全局代理、`setx` 写系统级变量。
- 跨平台(macOS/Linux)、非 Antigravity 应用的适配。
- 账号、地区、KYC 相关任何操作。

## 3. 功能清单

| ID | 功能 | 命令 | 副作用 |
|---|---|---|---|
| F1 | 载入并校验 profile,校验失败给出逐条原因 | `Invoke-Plan.ps1` | 无 |
| F2 | 自动探测安装目录、主程序、语言服务、配置目录、日志目录 | `Invoke-Plan.ps1` | 无 |
| F3 | 生成动作计划(每条含 Kind / RequiresAdmin / Artifact) | `Invoke-Plan.ps1` | 无 |
| F4 | 生成启动器 `.bat`(注入 5 个环境变量 + 可选 `--disable-quic`) | `Invoke-Apply.ps1` | 写 `out\` |
| F5 | 打补丁到 `settings.json`(先备份,保留原有键,幂等) | `Invoke-Apply.ps1` | 改配置 |
| F6 | 生成 Clash 规则片段(4 条域名 + 可选进程名) | `Invoke-Apply.ps1` | 写 `out\` |
| F7 | 生成防火墙 fail-closed 脚本(**只生成不执行**) | `Invoke-Apply.ps1` | 写 `out\` |
| F8 | 生成 sing-box 本地中继配置(**只生成不执行**) | `Invoke-Apply.ps1` | 写 `out\` |
| F9 | 只读验证 V1–V7,输出判定表 | `Invoke-Verify.ps1` | 读操作 |
| F10 | 回滚:删除产物、还原 settings 备份 | `Invoke-Rollback.ps1` | 撤销 |
| F11 | 自检:8 项单元测试,临时目录内运行 | `tests\Run-Tests.ps1` | 仅临时目录 |

## 4. 目录结构

```
20261205_0dcloud4AI\
├─ SKILL.md                       技能入口(Agent Skill 元数据 + 工作流)
├─ README.md                      项目概览与 5 分钟上手
├─ PROJECT_DRAFT.md               本文件
├─ CHANGELOG.md / LICENSE
├─ .gitignore
├─ config\
│  └─ antigravity.profile.json    唯一配置源:路径、代理、域名、开关
├─ scripts\
│  ├─ Ag.psm1                     核心模块(探测/计划/生成/验证/回滚)
│  ├─ Invoke-Plan.ps1             只读:现状 + 计划
│  ├─ Invoke-Apply.ps1            落地:生成产物 + 打补丁
│  ├─ Invoke-Verify.ps1           只读:七项验证
│  └─ Invoke-Rollback.ps1         撤销
├─ out\                           运行时产物(可删,由 Apply 重建)
│  ├─ start-antigravity.bat
│  ├─ clash-rules.yaml
│  ├─ apply-firewall.ps1
│  └─ singbox-local-relay.json
├─ references\
│  ├─ 01-architecture.md          分层与两道关口
│  ├─ 02-runbook.md               操作手册(逐步)
│  ├─ 03-verification.md          V1–V7 判定标准
│  └─ 04-limitations.md           能力边界与已知缺口
├─ assets\
│  └─ settings.fragment.json      四键片段模板
└─ tests\
   └─ Run-Tests.ps1               自检套件
```

## 5. 实现步骤

| 阶段 | 内容 | 产出 | 完成判据 |
|---|---|---|---|
| S1 | 定义配置 schema 与默认值 | `config\antigravity.profile.json` | 通过 `Assert-AgProfile` |
| S2 | 实现探测与计划 | `Ag.psm1` 的 `Resolve-AgInstall` / `New-AgPlan` | 在未安装环境返回 `Found=false` 而非抛异常 |
| S3 | 实现产物生成 | `New-AgLauncher` / `New-AgClashRules` / `New-AgFirewallScript` / `New-AgRelayConfig` | 四个文件内容可人工审阅 |
| S4 | 实现 settings 打补丁 | `Set-AgProxySettings` | 幂等、保留原键、先备份 |
| S5 | 实现只读验证 | `Invoke-AgVerify` | 七项各有 Pass/Fail/Skip/Manual |
| S6 | 实现回滚与自检 | `Invoke-Rollback` + `tests\Run-Tests.ps1` | 8 项测试全绿 |

## 6. 验收标准

| AC | 判据 | 验证方式 |
|---|---|---|
| AC1 | `Invoke-Plan.ps1` 在无管理员权限下可运行,不改任何文件 | 比较运行前后工作区文件哈希 |
| AC2 | profile 中端口写成 70000 时,报错明确指出 `proxy.port out of range` | `tests\Run-Tests.ps1` T2 |
| AC3 | `settings.json` 打补丁后,原有键一个不少,新增 4 个代理键 | T3 |
| AC4 | 同一补丁执行两次,文件内容完全一致(幂等) | T4 |
| AC5 | 启动器含 5 个变量与正确的代理 URL,且为 ASCII 无 BOM | T5 |
| AC6 | 规则片段含 4 条 `DOMAIN-SUFFIX` | T6 |
| AC7 | 回滚后 `out\` 为净空、`settings.json` 与备份内容一致 | 手工 + T7 |
| AC8 | `Invoke-Verify.ps1` 在 0dcloud 未启动时给出 `Fail` 而非崩溃 | 手工 |

## 7. 合理假设

| # | 假设 | 若不成立的影响 |
|---|---|---|
| A1 | 17891 为 mixed 或 HTTP CONNECT 端口 | 若为纯 SOCKS5,需改 `proxy.url` 为 `socks5://`,且 Go 侧兼容性下降 |
| A2 | 0dcloud 监听 `127.0.0.1`(非仅 `::1`) | 需把 host 改为 `::1` 并在 URL 中加方括号 |
| A3 | Antigravity 采用 Inno/User 安装,路径为 `%LOCALAPPDATA%\Programs\...` | 探测失败时由用户手填 `exe` 绝对路径 |
| A4 | 应用从用户进程启动,可继承环境变量 | 若为服务/计划任务启动,需改用户级变量或驱动分流 |
| A5 | 语言服务由主进程拉起,继承同一环境 | 若独立拉起,需为它单独准备启动链 |
| A6 | 用户可接受"由启动器启动"这一使用约束 | 否则退化为 `setx` 全局变量,隔离性下降 |
| A7 | 系统未启用 IPv6-only 出口,且无企业 TLS 拦截 | 会出现证书类误报,需先排查中间人 |
| A8 | 脚本以 ASCII 编写(规避 PS 5.1 对无 BOM UTF-8 的误读) | 中文提示需移至 `.md` 文档 |

## 8. 风险与对策

| 风险 | 对策 |
|---|---|
| 防火墙 fail-closed 配错导致应用彻底断网 | 脚本只生成不执行;执行前打印将创建/删除的规则名;保留一键删除脚本 |
| 打补丁破坏 `settings.json` | 打补丁前强制备份;JSON 解析失败即中止,不写入 |
| 应用更新后路径变化 | 每次运行重新探测,不硬编码版本号 |
| 用户忘记用启动器 | 启动器改名带前缀 `[0dcloud]`;Plan 输出中给出提醒 |
