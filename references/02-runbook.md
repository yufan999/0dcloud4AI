# 02 · 操作手册

> 全程不需要 TUN。所有命令在项目根目录执行。
> 约定:凡标注「需管理员」的步骤,都要在**以管理员身份运行**的 PowerShell 中执行。

---

## 步骤 0 · 前置确认(3 分钟)

| 检查 | 怎么做 | 期望 |
|---|---|---|
| 0dcloud 已连接且节点非香港 | 客户端主界面 | 显示已连接,延迟正常 |
| 17891 在监听 | 运行 `Invoke-Plan.ps1` 后看 V1,或 `netstat -ano \| findstr :17891` | `LISTENING`,进程 `0dcloudCore` |
| 17891 是 HTTP 还是 SOCKS | 客户端「设置 → 端口」看是否标 `Mixed` / `mixed-port` | 若只有 `socks-port`,先看步骤 6 |

> 若 0dcloud 正在使用"系统代理",**先关掉**。开着会让"外壳通、后端不通"变得难以归因,而且系统代理会影响其他软件,与本项目目标冲突。

## 步骤 1 · 探测与计划(零副作用)

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\Invoke-Plan.ps1
```

要看的三个输出:

1. `install dir` / `main executable` 是否指向你机器上的真实路径;
2. `language server` 是否解析出实际文件(不是 `NOT FOUND`);
3. `Planned actions` 中哪些是 `DO`、哪些是 `SKIP`。

自动探测失败时,手动指定:

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\Invoke-Plan.ps1 -ExePath "C:\完整\路径\Antigravity.exe"
```

## 步骤 2 · 生成产物并打补丁

先空跑一遍看清单:

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\Invoke-Apply.ps1 -PlanOnly
```

确认后正式执行:

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\Invoke-Apply.ps1
```

- 提示 `Proceed? Type yes` 时才真正落盘。
- 只生成产物、不改应用配置:`-SkipSettings`。
- 想连防火墙脚本和中继配置一起生成:`-IncludeOptional`(只在内存里启用,不改配置文件)。

产物落点:

| 文件 | 用途 |
|---|---|
| `out\start-antigravity.bat` | 注入 5 个环境变量 + `--disable-quic` 后启动应用 |
| `out\clash-rules.yaml` | 4 条域名规则,粘到 0dcloud |
| `out\apply-firewall.ps1` | 可选:fail-closed 出站限制 |
| `out\singbox-local-relay.json` | 可选:本地二级中继 |
| `out\manifest.json` | 回滚依据,勿手改 |

`settings.json` 会被合并进 4 个键(`http.proxy`、`http.proxySupport`、`http.proxyStrictSSL`、`http.noProxy`),原有键一个不动,改动前生成 `settings.json.bak-<时间戳>`。

## 步骤 3 · 粘贴域名规则(关口 2)

打开 `out\clash-rules.yaml`,把 `PROXY_GROUP_NAME` 替换为 0dcloud「代理」页面里**真实的组名**(含 emoji 与空格,照抄),然后粘到规则的 `MATCH` 之前。

只有 UI 没有 YAML 编辑时:在「规则/分流」里逐条添加 4 个 `DOMAIN-SUFFIX`,指向同一代理组。确认处于**规则模式**,不是全局或直连。

> 不改这一步的后果:请求到了代理,却被判 DIRECT 放行,表现为超时。

## 步骤 4 · 用启动器启动

```powershell
.\out\start-antigravity.bat
```

三条纪律:

1. **不要**用桌面原图标、开始菜单、任务栏固定项——它们不继承变量。
2. 改动前先把应用**彻底退出**(任务管理器确认 `Antigravity.exe` 与 `language_server.exe` 都没了),否则 Electron 会复用旧实例。
3. 若有开机自启项,先禁用,避免"一个带变量的实例 + 一个不带的实例"并存。

## 步骤 5 · 验证

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\Invoke-Verify.ps1 -IncludeNetwork
```

判定见 `03-verification.md`。要点:**V7 反证**必须做——停掉 0dcloud 后应用必须立刻失败;若仍能用,说明流量根本没走代理。

## 步骤 6 ·(仅纯 SOCKS5 时)

若 17891 只提供 SOCKS5:

1. 把 `config\antigravity.profile.json` 的 `proxy.url` 改为 `socks5://127.0.0.1:17891`;
2. 重新执行步骤 2;
3. 注意:Go 语言服务对 `socks5://` 环境变量的支持不稳定,失败时改用下面的防火墙方案,或在 0dcloud 里另开一个 HTTP 端口。

## 步骤 7 ·(可选)强制层:防火墙 fail-closed

只在 V7 反证失败,或需要"连更新器也走代理"时启用。

```powershell
# 1. 生成脚本
powershell -ExecutionPolicy Bypass -File .\scripts\Invoke-Apply.ps1 -IncludeOptional -SkipSettings -Force

# 2. 人工审阅 out\apply-firewall.ps1(会阻断非回环出站)

# 3. 管理员 PowerShell 中执行
.\out\apply-firewall.ps1

# 4. 撤销
.\out\apply-firewall.ps1 -Remove
```

规则形态:允许目标 exe 访问 `127.0.0.1:17891`,阻断其余 IPv4 目标。**代理一停,应用立刻断网**——这正是 fail-closed 的含义。

## 步骤 8 · 回滚

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\Invoke-Rollback.ps1 -PlanOnly   # 先看要撤什么
powershell -ExecutionPolicy Bypass -File .\scripts\Invoke-Rollback.ps1            # 输入 yes 执行
```

它会:还原最近一份 `settings.json.bak-*`、删除 `manifest.json` 里登记的产物、删除清单本身。用户数据、凭据、工作区不受影响。

撤销顺序建议:**先撤应用侧(产物 + 配置),再撤系统侧(防火墙规则、系统代理)**。顺序反了会出现"变量指向已关闭端口"的 `connection refused`,容易误判成改坏了。

---

## 日常启动与重跑时机

首次跑完 Plan → Apply → Verify 之后,**日常只需要**:

```powershell
.\out\start-antigravity.bat     # Antigravity
.\out\start-gemini.bat          # Gemini App
```

前提两条:0dcloud 已连接;不用桌面原图标启动。环境变量/启动参数只存在于该启动器拉起的进程树里,所以关掉应用再重新双击 bat 即可,不需要重跑 Apply。

**必须重跑 Apply 的情况(仅这几种)**

| 触发 | 原因 | 先看哪里 |
|---|---|---|
| 应用升级/重装,安装目录或 exe 名变了 | 启动器里写死了绝对路径 | `Invoke-Plan.ps1` 的 P1 输出 |
| `out\` 被删或换机器 | 产物不随应用走 | 目录不存在 |
| 改了 profile(端口、域名、组名、开关) | 产物是生成物,不会自动跟随 | — |
| `settings.json` 被重置(重装、清配置、换账户) | 补丁丢失 | Verify 的 V4 |
| 0dcloud 本地端口变了 | 启动器与规则里都写着端口 | Verify 的 V1 |
| 新增或改名了进程 | 防火墙规则按 exe 路径写死 | 审阅 `apply-firewall-<appId>.ps1` |
| 换了订阅,代理组名变了 | 规则引用的组名失效(Clash 静默丢规则) | `clash.proxyGroupConfirmed` |

**不需要重跑**:关掉应用再开、重启电脑、切换节点(端口不变即可)、改 0dcloud 的规则模式。

## 多应用

两个应用互不干扰:`-App gemini` 只读写 `config\gemini.profile.json` 与 `out\*-gemini.*`。同时启用时,两台启动器各拉各的进程树,规则片段分别粘贴(或合并成一份,`DOMAIN-SUFFIX` 可共存)。

Gemini App 的 `settings.json` 只有快捷键与界面偏好,**没有代理键**,所以它的补丁被显式关闭;代理靠启动器的 `--proxy-server`。若启动器桩进程丢了参数,Verify 的 V8 会直接报 `Fail`。

---

## 日常使用清单

- [ ] 0dcloud 已连接,节点非香港
- [ ] 从 `out\start-antigravity.bat` 启动
- [ ] 应用更新后重跑 `Invoke-Plan.ps1`,确认语言服务路径仍被正确解析
- [ ] 若启用了防火墙规则,应用更新换了路径,需重新生成并替换规则
