# Copilot 中转：Claude Code + Codex 用户指南

让 **Claude Code** 和 **Codex** 都走本机的 `copilot-api` 中转，从而使用 **GitHub Copilot 额度**，不需要 Anthropic / OpenAI 官方 API key。

> 仅限你本人或获组织授权的 Copilot 账号使用。`copilot-api` 是逆向代理，非官方支持，可能随时失效。不要把任何凭据文件复制到别的机器。

---

## 一、原理

```
GitHub Copilot 授权
  └─ copilot-api            监听 http://localhost:4141   （OpenAI/Anthropic 兼容）
        ├─ Claude Code  ───────────────► 直接连 4141（Anthropic /v1/messages）
        └─ responses-proxy   监听 4142   （补一个 /v1/responses 端点）
              └─ Codex   ──────────────► 连 4142（OpenAI Responses API）
```

为什么是两层端口：

- **4141 `copilot-api`**：核心，把 Copilot 包装成标准 API。Claude Code 原生支持 Anthropic 接口，直接连它即可。
- **4142 `responses-proxy`**：Codex 用的是 OpenAI 的 **Responses API**（`/v1/responses`），copilot-api 默认没这个端点。所以本机加一层轻量代理：
  - `/v1/responses` → 转发到 Copilot 后端（并补上 Copilot 要求的 IDE 请求头）；
  - 其它请求 → 透传回 4141。

两个服务由一个**看门狗**常驻守护：开机自启、每 15 秒检查、挂了自动重启。

---

## 二、安装（一键）

在 PowerShell 里 **cd 到本 skill 目录**（包含 SKILL.md 的那个文件夹），然后运行：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File ".\scripts\Setup-CopilotBridge.ps1"
```

脚本不绑定用户名，也不要求固定安装目录：会自动探测 Node.js，并把配置写入当前登录用户的主目录。如需自定义端口或模型：

```powershell
.\scripts\Setup-CopilotBridge.ps1 -ApiPort 4141 -ProxyPort 4142 -ClaudeModel "claude-opus-4.8" -CodexModel "gpt-5.5"
```

脚本是幂等的，可重复运行。过程中**唯一需要你手动**的一步：copilot-api 首次启动会要求 GitHub 设备授权——按提示打开 https://github.com/login/device 输入屏幕上的设备码即可。授权后凭据保存在 `~/.local/share/copilot-api/github_token`，以后不用再授权。

安装完成后**新开一个终端**，直接用 `claude` 或 `codex`。

---

## 三、日常使用

### 启动服务

正常**不用手动启动**——看门狗已常驻、开机自启、崩溃自动重启。

如果你确实手动关掉了看门狗，重新拉起：

```powershell
Start-Process powershell.exe -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-WindowStyle','Hidden','-File',"$env:USERPROFILE\.codex\Watchdog-CopilotServers.ps1"
```

### 判断服务是否在跑

看端口：

```powershell
Get-NetTCPConnection -State Listen -LocalPort 4141,4142 -ErrorAction SilentlyContinue | Select-Object LocalPort,OwningProcess
```

探活（确认能真正响应，不只是端口开着）：

```powershell
foreach($p in 4141,4142){ try { $c=(Invoke-RestMethod "http://localhost:$p/v1/models" -TimeoutSec 5).data.Count; "$p OK 模型数=$c" } catch { "$p 不可用" } }
```

两行都 `OK 模型数=NN` 即健康。

看门狗日志：

```powershell
Get-Content "$env:USERPROFILE\.local\share\copilot-api\logs\watchdog.log" -Tail 20
```

### 直接使用

```powershell
claude        # 启动 Claude Code
codex         # 启动 Codex
```

---

## 四、切换模型

### 先看有哪些可用模型

```powershell
(Invoke-RestMethod "http://localhost:4141/v1/models").data.id
```

### 永久切换

**Claude** — 编辑 `~/.claude/settings.json` 里的 `"model"`：

```json
"model": "claude-opus-4.8"
```

**Codex** — 编辑 `~/.codex/config.toml` 里的 `model`：

```toml
model = "gpt-5.5"
```

改完重启对应工具即可，服务本身不用重启。

### 临时切换（只改这一次，不动文件）

```powershell
claude --model claude-opus-4.7
codex  -m gpt-5.4
```

---

## 五、关键坑：Codex 一直要我登录

如果直接敲 `codex` 看到这个界面：

```
Sign in with ChatGPT / Sign in with Device Code / Provide your own API key
```

**原因**：Codex 首启的登录引导只看 `~/.codex/auth.json` 是否存在。**只设环境变量不够**，必须写这个文件。

**修复**（一键脚本已自动做；手动补救如下）：

```powershell
$env:OPENAI_BASE_URL = 'http://localhost:4142/v1'
'sk-dummy' | codex login --with-api-key
```

成功后 `~/.codex/auth.json` 应为：

```json
{ "auth_mode": "apikey", "OPENAI_API_KEY": "sk-dummy" }
```

并确保用户环境变量已持久化（脚本已设置）：

```powershell
[Environment]::SetEnvironmentVariable('OPENAI_API_KEY','sk-dummy','User')
[Environment]::SetEnvironmentVariable('OPENAI_BASE_URL','http://localhost:4142/v1','User')
```

**验证**：新终端里 `codex exec --skip-git-repo-check "Reply with exactly: NO_LOGIN_OK"`，应直接返回结果、不弹登录。

> 运行时可能看到 `WebSocket 502 Bad Gateway` 告警——这是预期噪音，Codex 会自动回退 HTTPS，不影响使用。

---

## 六、故障速查

| 现象 | 处理 |
| --- | --- |
| Claude 报 401/403 | 4141 是否在跑；token 失效就重新授权：`npx copilot-api@latest auth` 再 `start` |
| Codex 又弹登录 | 检查 `~/.codex/auth.json` 是否存在且为 apikey 模式；按第五节重写 |
| Codex 连不上 | 4142 是否在跑（看门狗是否存活）；4142 依赖 4141，先确认 4141 |
| 两个端口都没起 | 手动拉看门狗（第三节命令）；看 `watchdog.log` |
| 端口被占用 | `Get-NetTCPConnection -State Listen -LocalPort 4141,4142`，改端口需同步改三处配置 |

### 改端口（进阶）

- copilot-api：`--port <新端口>`（改看门狗里的启动参数）
- Claude：改 `~/.claude/settings.json` 的 `ANTHROPIC_BASE_URL`
- 代理：改 `~/.codex/responses-proxy.js` 的 `COPILOT_API_PORT` / `PROXY_PORT`
- Codex：改 `~/.codex/config.toml` 的 `openai_base_url`，以及用户环境变量 `OPENAI_BASE_URL`

---

## 七、相关文件位置

| 用途 | 路径 |
| --- | --- |
| Claude 配置 | `~/.claude/settings.json` |
| Codex 配置 | `~/.codex/config.toml` |
| Codex 免登录凭据 | `~/.codex/auth.json` |
| 4142 代理脚本 | `~/.codex/responses-proxy.js` |
| 常驻看门狗 | `~/.codex/Watchdog-CopilotServers.ps1` |
| 开机启动器 | `~/StartCopilotAPI.bat`（已复制到启动文件夹） |
| copilot-api 凭据 | `~/.local/share/copilot-api/github_token`（**勿外传**） |
| 看门狗日志 | `~/.local/share/copilot-api/logs/watchdog.log` |

---

## 八、安全须知

- 绝不复制以下到别的机器：`github_token`、`auth.json`、任何含 `Bearer / ghp_ / github_pat_ / eyJ... / sk-...` 的文件或历史记录。
- 换机器请重新运行安装脚本并重新走 GitHub 授权。
