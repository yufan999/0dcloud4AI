# 0dcloud4AI

让 AI 桌面应用的网络请求经 **0dcloud**(`127.0.0.1:17891`)出网,**不启用 TUN**。当前支持两个应用,机制不同:

| App | 目录 | 代理机制 | settings.json 补丁 |
|---|---|---|---|
| **Antigravity** | `config\antigravity.profile.json` | 进程环境变量(Go 后端只认 env)+ `settings.json`(覆盖 Electron 外壳) | 有 |
| **Gemini App** | `config\gemini.profile.json` | **Windows 系统代理**(该应用拒绝 `--proxy-server`,见下) | 无(其 settings.json 只有快捷键/界面偏好) |

> 状态:**两个应用均已在本机实测可用**(2026-12-05)。自检 43 项断言全通过。

切换目标用 `-App gemini`,不带该参数默认 `antigravity`。

---

## 一、日常使用(只需两步)

```powershell
# 1. 确认 0dcloud 已连接(节点避开香港);Gemini 还需要"系统代理"开着
# 2. 启动对应应用
.\out\start-antigravity.bat
.\out\start-gemini.bat
```

就这些。关掉应用、重启电脑、换节点都**不需要**重跑 Apply。

两个 bat 的作用差异:

| 启动器 | 实际做了什么 | 能否用桌面原图标替代 |
|---|---|---|
| `start-antigravity.bat` | 注入 5 个代理环境变量 + `--disable-quic` | **不能**。图标启动不继承变量,Go 后端会直连 |
| `start-gemini.bat` | 只加 `--disable-quic` | 勉强可以,但会保留 HTTP/3(UDP 443)绕过系统代理的可能,建议仍用它 |

**Gemini 的前提是系统代理开着**——它不走环境变量,而 `--proxy-server` 被应用自身的安全护栏拒绝:

```
[ERROR] [security] Gemini: refusing to start - a debugging, network-override,
or local script/asset injection switch is present on the command line. (switch: --proxy-server)
```

代价必须说清:系统代理是**全局**的,其他读取系统代理的软件也会走 0dcloud。Gemini 做不到"仅该应用走代理"——这是应用侧限制。要恢复隔离,只能上 Proxifier / ProxyBridge 一类进程级驱动。

## 二、首次部署

```powershell
cd 0dcloud4AI

# 1. 只看现状与计划(零副作用)
.\scripts\Invoke-Plan.ps1
.\scripts\Invoke-Plan.ps1 -App gemini

# 2. 生成产物并打补丁(Antigravity 会写 settings.json,先备份)
.\scripts\Invoke-Apply.ps1
.\scripts\Invoke-Apply.ps1 -App gemini

# 3. 把规则粘进 0dcloud(粘在 MATCH 之前)
#    out\clash-rules-antigravity.yaml / out\clash-rules-gemini.yaml

# 4. 用启动器启动,然后验证
.\scripts\Invoke-Verify.ps1 -IncludeNetwork
.\scripts\Invoke-Verify.ps1 -App gemini -IncludeNetwork

# 5. 需要撤回时(按 app 分别回滚)
.\scripts\Invoke-Rollback.ps1
.\scripts\Invoke-Rollback.ps1 -App gemini
```

## 三、何时必须重跑 Apply

| 触发 | 原因 | 先看哪里 |
|---|---|---|
| 应用升级/重装,目录或 exe 名变了 | 启动器写死绝对路径 | Plan 的 P1 |
| `out\` 被删或换机器 | 产物不随应用走 | 目录不存在 |
| 改了 profile(端口、域名、组名、开关) | 产物不会自动跟随 | — |
| `settings.json` 被重置(仅 Antigravity) | 补丁丢失 | Verify 的 V4 |
| 0dcloud 本地端口变了 | 启动器与规则都写着端口 | Verify 的 V1 |
| 新增或改名了进程 | 防火墙规则按 exe 路径写死 | 审阅 `apply-firewall-<appId>.ps1` |
| 换订阅后代理组名变了 | Clash 对未知组名静默丢规则 | `proxyGroupConfirmed` |

## 四、命令与参数

| 脚本 | 作用 | 副作用 |
|---|---|---|
| `scripts\Invoke-Plan.ps1` | 探测安装、校验配置、输出动作计划 | 无 |
| `scripts\Invoke-Apply.ps1` | 生成产物 + 打 settings 补丁 | 写 `out\`、改配置(先备份) |
| `scripts\Invoke-Verify.ps1` | V1–V8 只读验证 | 无(`-IncludeNetwork` 发一次 HEAD 请求) |
| `scripts\Invoke-Rollback.ps1` | 还原备份、删除产物 | 撤销 |
| `scripts\Export-Skill.ps1` | 打包为可分发的 skill zip | 写 `dist\` |
| `tests\Run-Tests.ps1` | 43 项自检,全程在 `%TEMP%` | 仅临时目录 |

常用开关:

- `-App <antigravity|gemini>`:选择目标,决定读哪份 profile 与产物前缀。
- `-ProxyGroup "<组名>"`:Plan 仅内存预览;Apply 写回 profile(先备份)并置 `proxyGroupConfirmed`。
- `-ExePath "<exe 全路径>"`:自动探测失败时手动指定。
- `-PlanOnly` / `-SkipSettings` / `-IncludeNetwork` / `-IncludeOptional`:空跑、不碰配置、真实探测、附带生成可选产物。

## 五、验证项与策略差异

| ID | 含义 | 适用 |
|---|---|---|
| V1 | 代理端口在监听 | 全部 |
| V2 | 经代理能拿到任意 HTTP 响应 | 全部 |
| V3 | 应用进程在跑 | 全部 |
| V4 | `settings.json` 含 `http.proxy` | 仅 Antigravity |
| V5 | 子进程环境变量继承(**人工**) | 仅 Antigravity |
| V6 | 日志特征扫描 | 全部 |
| V7 | 因果反证(**人工**:断代理后必须失败) | 全部 |
| V8 | Antigravity 无;Gemini 查**系统代理**是否指向 17891 | 仅 Gemini |

V7 是唯一能证明"流量真的走了代理"的检查,建议至少做一次。

## 六、目录结构

```
20261205_0dcloud4AI\
├─ SKILL.md / README.md / PROJECT_DRAFT.md / CHANGELOG.md / LICENSE
├─ config\
│  ├─ antigravity.profile.json
│  └─ gemini.profile.json
├─ scripts\  (Ag.psm1 + 4 个 Invoke-* + Export-Skill.ps1)
├─ references\  (01 架构 / 02 操作 / 03 验证 / 04 边界)
├─ assets\settings.fragment.json
├─ out\         产物,按 <appId> 区分
│  ├─ start-antigravity.bat / start-gemini.bat
│  ├─ clash-rules-<appId>.yaml
│  ├─ apply-firewall-<appId>.ps1     默认生成,从不自动执行
│  ├─ singbox-relay-<appId>.json     需 -IncludeOptional
│  └─ manifest-<appId>.json          回滚依据
└─ tests\Run-Tests.ps1
```

## 七、作为 Skill 使用

```powershell
.\scripts\Export-Skill.ps1                      # 打包到 dist\
Expand-Archive .\dist\0dcloud4ai-0.1.4.zip -DestinationPath $env:TEMP\pkg -Force
Copy-Item -Recurse -Force "$env:TEMP\pkg\0dcloud4ai" "$env:USERPROFILE\.workbuddy\skills\"
```

## 八、设计取舍

1. **脚本全 ASCII**。PS 5.1 会把无 BOM 的 UTF-8 `.ps1` 当 ANSI 读,中文注释会变乱码甚至改变语义。代价是控制台英文,收益是不因编码翻车。
2. **默认只计划、不执行**。Apply 需输入 `yes` 才落盘;防火墙脚本只生成不运行;改配置前强制备份。
3. **不信任单一可执行文件路径**。Antigravity 的语言服务、Gemini 的版本化 `app-<version>\`,都用候选列表 + 模式搜索兜底。

## 九、安全与边界

- 不下载安装任何二进制;不启用 TUN;不改系统代理(**Gemini 例外:它必须依赖你手动开启的系统代理**)。
- 唯一动过的注册表是 Gemini 的开机自启项,已删除,见下。
- `apply-firewall-<appId>.ps1` 会阻断目标程序的非回环出站,必须人工审阅后以管理员运行,可用 `-Remove` 撤销。
- 只覆盖 HTTP/HTTPS;QUIC 用 `--disable-quic` 规避;非 HTTP 原始连接仍需防火墙层才能强制。

## 十、当前状态与已知问题

| 项 | 状态 |
|---|---|
| Antigravity | 可用。`settings.json` 已含 `http.proxy`;语言服务为 `resources\bin\language_server.exe` |
| Gemini App | 可用。走系统代理;`--proxy-server` 被应用拒绝,启动器已不带该参数 |
| 开机自启 | **已关闭**:`Roaming\gemini\settings.json` 的 `openAtLogin: false`,并删除 `HKCU\...\Run\Gemini`。恢复方法见 `out\autostart-gemini-restore.txt` |
| 代理组名 | 已确认为 `Proxy`(Selector),另有 `GLOBAL`、`故障转移`、`自动选择` |
| 待补 | 0dcloud「自定义代理域名」当前缺 `googleapis.com`(OAuth 与 Cloud Code 都走该域);未补也能通,说明规则命中了兜底策略,但显式补上更稳 |
| 版本 | v0.1.4,自检 43 项通过 |

## 十一、源流与致谢

本仓库是 `Joker-chichi/claude-proxy-guard` 的 fork,沿用其 MIT 许可并保留原作者版权声明(见 `LICENSE`)。

当前分支的实现是**独立编写的 PowerShell 工具链**,未复用上游代码;上游的 fail-closed 出站隔离思路与 Windows 隔离设计对本项目有参考价值。上游的 Claude 专用脚本与文档已从本分支移除,但仍可从 git 历史中取回。
