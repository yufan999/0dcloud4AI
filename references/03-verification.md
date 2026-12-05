# 03 · 验证标准

验证目标不是"能打开",而是**证明不存在旁路**。

`Invoke-Verify.ps1` 输出七个检查项,状态取值为 `Pass / Fail / Skip / Manual`。
`Overall` 的取值:`Pass`(全绿且无 Manual)、`NeedsReview`(无 Fail 但有 Manual)、`Fail`(至少一项 Fail)。

---

## 检查项定义

| ID | 名称 | 机制 | 通过标准 | 常见失败含义 |
|---|---|---|---|---|
| V1 | 代理端口监听 | `Get-NetTCPConnection -LocalPort 17891 -State Listen` | 有监听,且进程为 0dcloud | 客户端未启动 / 端口不是 17891 / 只监听 `[::1]` |
| V2 | 代理隧道可达 | 经代理发一次 `HEAD https://oauth2.googleapis.com/token` | 返回**任意** HTTP 状态码(401/403/404 均算通) | `refused` = 端口不对;`timeout` = 节点或规则有问题 |
| V3 | 应用进程在跑 | `Get-Process` 按配置的进程名 | 至少一个在运行 | 未启动,或不是用启动器启动的 |
| V4 | `settings.json` 已生效 | 解析 JSON 比对 `http.proxy` | 与配置一致 | 未打补丁 / JSON 写坏 / 补丁打到了另一个产品线目录 |
| V5 | 子进程继承变量 | **人工**:Process Explorer 看 `language_server.exe` 的 Environment | 存在 `HTTP_PROXY` | 从旧快捷方式启动 → 变量未继承 |
| V6 | 日志特征扫描 | 扫日志目录尾部 400 行 | 无已知失败特征 | 见下表 |
| V7 | 因果反证 | **人工**:停掉 0dcloud 再试 | 应用**立即失败** | 仍能用 → 存在旁路 |
| V8 | Chromium 参数是否到达进程 | `Get-CimInstance Win32_Process` 读命令行(仅 `proxyStrategy: chromium` 的应用) | 命令行含 `--proxy-server` | 启动器桩进程丢参数 → 改指向 `app-<version>\` 下的真实 exe |

> V5 只对 `proxyStrategy: envvars` 的应用有意义(Antigravity)。Gemini App 走 Chromium 参数,该项显示 `Skip`,由 V8 覆盖。

## V2 的判读要点

HTTP 代理是隧道:能拿到**任何** HTTP 响应,就说明 CONNECT 成功、链路通了。

| 现象 | 结论 |
|---|---|
| `200` / `401` / `403` / `404` / `405` | 通。注意 `403` 也可能是节点地域问题,需结合 V6 |
| `connection refused` | 不通:端口没人监听,或 host 填错(如客户端只听 `::1` 而你填 `127.0.0.1`) |
| `timeout` / `operate timeout` | 代理通了但出不去:节点失效、规则判了 DIRECT、或上游被阻断 |
| `407` | 代理要求认证:需把凭据写进 URL |

## V6 的日志特征对照

| 关键字 | 含义 | 处置 |
|---|---|---|
| `proxyconnect tcp: ... connection refused` | 进程拿到了代理变量,但端口没人听 | 核对端口、确认 0dcloud 在跑 |
| `dial tcp ... i/o timeout` | 仍在直连,变量未生效 | 回 `02-runbook.md` 步骤 4,用启动器并彻底重启 |
| `not available in your country` / `location is not supported` | 地域校验失败 | 换美/日/新节点 |
| `x509` / `certificate verify failed` | TLS 信任问题 | 校准系统时间;查是否有安全软件做 TLS 拦截 |

> 该扫描是**特征匹配**,不是因果证明。命中即提示方向,不命中也不代表一定正常——仍需 V7。

## V7 是最重要的一项

所有其他检查都只能证明"配置看起来对",只有 V7 能证明"流量确实走了代理"。

做法:

1. 保持应用运行,正常发一条消息,确认有回复;
2. 在 0dcloud 里**断开连接**(不是退出客户端,而是断开节点);
3. 再发一条消息。

| 结果 | 结论 |
|---|---|
| 立刻报错/超时 | 正确。流量确实依赖代理 |
| 仍然正常回复 | **失败**。存在旁路:可能是系统代理残留、缓存、QUIC 直连,或应用走了另一条链路 |

出现第二种情况时,按顺序排查:

1. 系统代理是否仍开着(设置 → 网络 → 代理);
2. 是否从启动器启动(任务管理器看命令行);
3. 是否命中 QUIC(启动器应含 `--disable-quic`);
4. 是否只改了 `settings.json` 而没注入环境变量(此时只有外壳走代理);
5. 是否启用了防火墙规则但规则未命中路径。

## 全流程验收(建议顺序)

```
V1 → V4 → 启动应用 → V3 → V5 → V2 → V6 → 功能三连(登录/模型列表/发消息) → V7
```

功能三连的判读:

| 现象 | 说明 |
|---|---|
| 登录成功 + 模型列表能列出 + 消息有回复 | 三层全通 |
| 登录成功,模型列表转圈 | 只有外壳走代理,Go 层未继承变量 |
| 登录页打不开 | 外壳层未走代理 |

## 判定矩阵

| V1 | V2 | V4 | V5 | V7 | 结论 |
|---|---|---|---|---|---|
| Pass | Pass | Pass | Pass | Pass | 完成 |
| Pass | Pass | Fail | — | — | 外壳通、后端可能不通:补 `settings.json` |
| Pass | Pass | Pass | Fail | — | 补环境变量:用启动器启动 |
| Pass | Fail | — | — | — | 代理在跑但出不去:查节点与规则 |
| Fail | — | — | — | — | 0dcloud 未启动或端口不对 |
| 任意 | 任意 | 任意 | 任意 | Fail | 有旁路,按上节五步排查 |
