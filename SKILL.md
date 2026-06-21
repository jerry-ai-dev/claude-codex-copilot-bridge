---
name: copilot-bridge-setup
description: "在 Windows 上一键安装并配置 Claude Code 与 Codex，使其通过本地 copilot-api 中转走 GitHub Copilot 额度（不使用 Anthropic/OpenAI 官方 key）。当用户说'帮我配置 Claude Code 走 copilot'、'让 codex 用 copilot 额度'、'搭一套 copilot 中转'、'安装 claude code 和 codex'、'迁移这套 AI 工具到新机器'、'codex 一直要我登录怎么绕过'时触发。覆盖：安装 Node 与两个 CLI、写入配置、部署 4142 responses 代理、解决 Codex 强制登录问题、设置 4141/4142 常驻看门狗。仅用于用户本人或获授权的 Copilot 账号。"
---

# Copilot 中转：一键配置 Claude Code 与 Codex

本 skill 教 AI 在一台 Windows 机器上把 Claude Code 和 Codex 配置成「通过本地 `copilot-api` 中转、走 GitHub Copilot 额度」的形态，不使用 Anthropic / OpenAI 官方 API key。

## 架构（必须先理解）

```
GitHub Copilot 授权
  -> copilot-api          监听 4141   (Anthropic + OpenAI 兼容)
       -> Claude Code      直接连 4141 的 /v1/messages
       -> responses-proxy  监听 4142   (补齐 /v1/responses)
            -> Codex        连 4142 的 /v1/responses
```

- **4141 copilot-api**：核心基座，把 Copilot 暴露成 OpenAI/Anthropic 兼容 API。Claude Code 直接用。
- **4142 responses-proxy**：因为 Codex 用的是 OpenAI **Responses API**（`/v1/responses`），而 copilot-api 默认没这个端点，所以加一层本地代理转发到 Copilot 后端，其余请求透传回 4141。

## 边界与安全

- 只能用于用户本人或组织明确授权的 Copilot 账号。`copilot-api` 是逆向代理，非官方支持，可能失效。
- 绝不复制 `github_token`、`auth.json`、含 `Bearer/ghp_/github_pat_/eyJ/sk-` 的历史文件到别的机器。新机器一律重新走 GitHub 授权。

## 一键执行

**首选方式**：运行本 skill `scripts/` 目录下的安装脚本。脚本与本 SKILL.md 同级的 `scripts/` 子目录里，用它的实际绝对路径调用（AI 执行时已知本 skill 所在目录，拼接 `scripts\Setup-CopilotBridge.ps1` 即可）：

```powershell
# 在本 skill 目录下执行
powershell -NoProfile -ExecutionPolicy Bypass -File ".\scripts\Setup-CopilotBridge.ps1"
```

脚本不依赖任何用户名或固定安装路径：自动探测 Node.js 位置，配置写入当前用户的 `~/.claude`、`~/.codex`。

脚本是**幂等**的，可重复运行。它依次完成：

1. 用 winget 安装 Node.js LTS（已装则跳过）。
2. 全局安装 `@anthropic-ai/claude-code` 与 `@openai/codex`。
3. 把 npm 全局目录与 Node 目录写入用户 PATH。
4. 写入 `~/.claude/settings.json`（Claude 指向 4141）。
5. 写入 `~/.codex/config.toml`（Codex 指向 4142）。
6. 部署 `~/.codex/responses-proxy.js`（4142 代理，含必需的 Copilot IDE 头）。
7. **解决 Codex 强制登录**（见下节，关键）。
8. 部署看门狗 + 开机启动器，让 4141/4142 常驻并自动重启。
9. 启动 copilot-api 并触发 GitHub 设备授权（需用户在浏览器输入设备码）。
10. 健康检查 4141 与 4142。

脚本可带参数自定义端口与模型：

```powershell
.\Setup-CopilotBridge.ps1 -ApiPort 4141 -ProxyPort 4142 -ClaudeModel "claude-opus-4.8" -CodexModel "gpt-5.5"
```

## 关键坑：Codex 仍然要求登录

这是本方案最容易翻车的点，**必须按下面处理，否则用户直接敲 `codex` 会看到登录引导**：

```
Sign in with ChatGPT / Sign in with Device Code / Provide your own API key
```

**根因**：Codex 首次启动的 onboarding 界面只检查 `~/.codex/auth.json` 是否存在。仅设置 `OPENAI_API_KEY` 环境变量**不足以**跳过这个界面。

**正确解法（两步都要做）**：

1. 写入持久凭据文件 `auth.json`（这是跳过登录界面的决定因素）：

   ```powershell
   $env:OPENAI_BASE_URL = 'http://localhost:4142/v1'
   'sk-dummy' | codex login --with-api-key
   ```

   成功后 `~/.codex/auth.json` 内容应为：

   ```json
   { "auth_mode": "apikey", "OPENAI_API_KEY": "sk-dummy" }
   ```

2. 同时持久化环境变量（保证任何新终端都走 API key 模式）：

   ```powershell
   [Environment]::SetEnvironmentVariable('OPENAI_API_KEY','sk-dummy','User')
   [Environment]::SetEnvironmentVariable('OPENAI_BASE_URL','http://localhost:4142/v1','User')
   ```

**验证**：在清空环境变量的新终端里直接跑 `codex exec --skip-git-repo-check "Reply with exactly: NO_LOGIN_OK"`，应直接返回结果、不弹登录。`codex doctor` 中 auth 一项应显示 `auth is provided by environment` 或 apikey。

> 注：运行中可能出现 `WebSocket 502 Bad Gateway` 告警，这是预期噪音，Codex 会自动回退到 HTTPS，不影响可用性。

## copilot-api 首次授权（交互）

`copilot-api` 首次启动会打印设备码并要求用户在 https://github.com/login/device 输入。AI 执行到这一步时：

1. 把设备码和 URL 清楚地展示给用户。
2. 等用户确认完成授权后再继续健康检查。
3. 授权成功后 token 持久化在 `~/.local/share/copilot-api/github_token`，后续无需重复授权。

## 健康检查（收尾必做）

```powershell
foreach($p in 4141,4142){ try { $c=(Invoke-RestMethod "http://localhost:$p/v1/models" -TimeoutSec 6).data.Count; "$p OK models=$c" } catch { "$p DOWN" } }
```

两个端口都返回模型数即成功。再各跑一次 `claude` 与 `codex` 最小请求确认端到端通。

## 常见故障定位

| 现象 | 优先检查 |
| --- | --- |
| Claude 401/403 | 4141 是否在跑；token 是否失效 → 重新 `npx copilot-api@latest auth` |
| Codex 又弹登录 | `~/.codex/auth.json` 是否存在且为 apikey 模式 |
| Codex 报连不上 | 4142 是否在跑（看门狗是否存活） |
| 4142 起不来 | 它依赖 4141，先确认 4141 正常 |
| 端口被占 | `Get-NetTCPConnection -State Listen -LocalPort 4141,4142` |

## 交付给用户

完成后告诉用户：
- 服务已常驻，开机自启，挂了自动重启，平时无需手动启动。
- 直接用 `claude` 和 `codex` 即可。
- 切换模型的方法见同目录 `README.md`（用户指南）。
