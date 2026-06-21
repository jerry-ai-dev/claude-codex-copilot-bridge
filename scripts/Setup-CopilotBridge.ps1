#requires -Version 5.1
<#
.SYNOPSIS
  One-click setup: Claude Code + Codex routed through local copilot-api (GitHub Copilot quota).
.DESCRIPTION
  Idempotent. Safe to re-run. Installs Node + CLIs, writes configs, deploys the
  4142 responses proxy, BYPASSES Codex login, and installs a resident watchdog
  that keeps 4141/4142 alive across reboots.
.NOTES
  Only use with a Copilot account you own or are authorized to use.
#>
[CmdletBinding()]
param(
  [int]    $ApiPort      = 4141,
  [int]    $ProxyPort    = 4142,
  [string] $ClaudeModel  = 'claude-opus-4.8',
  [string] $CodexModel   = 'gpt-5.5',
  [switch] $SkipInstall,          # skip winget/npm installs (config-only run)
  [switch] $NoStart               # do not start services / authorize at the end
)

$ErrorActionPreference = 'Stop'

function Write-Step([string]$m){ Write-Host "==> $m" -ForegroundColor Cyan }
function Write-Ok  ([string]$m){ Write-Host "    $m" -ForegroundColor Green }
function Write-Warn2([string]$m){ Write-Host "    $m" -ForegroundColor Yellow }

# Locate the Node.js install directory without hardcoding a path.
function Find-NodeDir {
  $cmd = Get-Command node.exe -ErrorAction SilentlyContinue
  if ($cmd) { return (Split-Path -Parent $cmd.Source) }
  foreach ($c in @(
      (Join-Path $env:ProgramFiles 'nodejs'),
      (Join-Path ${env:ProgramFiles(x86)} 'nodejs'),
      (Join-Path $env:LOCALAPPDATA 'Programs\nodejs')
  )) {
    if ($c -and (Test-Path (Join-Path $c 'node.exe'))) { return $c }
  }
  return $null
}

$scriptDir   = Split-Path -Parent $MyInvocation.MyCommand.Path
$claudeDir   = Join-Path $env:USERPROFILE '.claude'
$codexDir    = Join-Path $env:USERPROFILE '.codex'
$proxyDest   = Join-Path $codexDir 'responses-proxy.js'
$watchdogDest= Join-Path $codexDir 'Watchdog-CopilotServers.ps1'

New-Item -ItemType Directory -Path $claudeDir -Force | Out-Null
New-Item -ItemType Directory -Path $codexDir  -Force | Out-Null

# ---------------------------------------------------------------------------
# 1. Node.js
# ---------------------------------------------------------------------------
$nodeDir = Find-NodeDir
if (-not $SkipInstall) {
  Write-Step 'Ensuring Node.js LTS is installed'
  if (-not $nodeDir) {
    winget install --id OpenJS.NodeJS.LTS --exact --accept-package-agreements --accept-source-agreements --silent
    $nodeDir = Find-NodeDir
    if (-not $nodeDir) { throw 'Node.js not found after install. Install Node.js LTS manually and re-run.' }
    Write-Ok "Node.js installed at $nodeDir."
  } else {
    Write-Ok "Node.js already present at $nodeDir."
  }
}
if (-not $nodeDir) { throw 'Node.js not found. Install Node.js LTS or run without -SkipInstall.' }

$npmCmd  = Join-Path $nodeDir 'npm.cmd'
$npxCmd  = Join-Path $nodeDir 'npx.cmd'
$nodeExe = Join-Path $nodeDir 'node.exe'
$env:Path = "$nodeDir;$env:Path"

# ---------------------------------------------------------------------------
# 2. CLIs (claude + codex)
# ---------------------------------------------------------------------------
if (-not $SkipInstall) {
  Write-Step 'Installing Claude Code + Codex CLIs (global)'
  & $npmCmd install -g '@anthropic-ai/claude-code' '@openai/codex' --force
  Write-Ok 'CLIs installed.'
}

# Resolve npm global prefix to locate shims.
$npmPrefix = (& $npmCmd config get prefix).Trim()
$claudeCmd = Join-Path $npmPrefix 'claude.cmd'
$codexCmd  = Join-Path $npmPrefix 'codex.cmd'

# ---------------------------------------------------------------------------
# 3. Persist PATH (Node dir + npm global bin)
# ---------------------------------------------------------------------------
Write-Step 'Persisting PATH entries (user scope)'
$userPath    = [Environment]::GetEnvironmentVariable('Path','User')
$machinePath = [Environment]::GetEnvironmentVariable('Path','Machine')
foreach ($p in @($nodeDir, $npmPrefix)) {
  if (($userPath -notlike "*$p*") -and ($machinePath -notlike "*$p*")) {
    $userPath = ($userPath.TrimEnd(';') + ';' + $p)
    [Environment]::SetEnvironmentVariable('Path', $userPath, 'User')
    Write-Ok "Added to user PATH: $p"
  }
}

# ---------------------------------------------------------------------------
# 4. Claude Code config -> port 4141
# ---------------------------------------------------------------------------
Write-Step 'Writing Claude Code settings'
$claudeSettings = [ordered]@{
  env = [ordered]@{
    ANTHROPIC_BASE_URL                        = "http://localhost:$ApiPort"
    ANTHROPIC_AUTH_TOKEN                      = 'sk-dummy'
    CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC  = '1'
    DISABLE_NON_ESSENTIAL_MODEL_CALLS         = '1'
  }
  model                       = $ClaudeModel
  enableAllProjectMcpServers  = $true
  forceLoginMethod            = 'console'
  skipDangerousModePermissionPrompt = $true
}
$claudeSettings | ConvertTo-Json -Depth 6 | Set-Content -Path (Join-Path $claudeDir 'settings.json') -Encoding UTF8
Write-Ok 'Claude settings written.'

# ---------------------------------------------------------------------------
# 5. Codex config -> port 4142
# ---------------------------------------------------------------------------
Write-Step 'Writing Codex config'
@"
model = "$CodexModel"
model_provider = "openai"
openai_base_url = "http://localhost:$ProxyPort/v1"

[windows]
sandbox = "elevated"
"@ | Set-Content -Path (Join-Path $codexDir 'config.toml') -Encoding UTF8
Write-Ok 'Codex config written.'

# ---------------------------------------------------------------------------
# 6. Deploy responses proxy + watchdog (from skill templates)
# ---------------------------------------------------------------------------
Write-Step 'Deploying responses-proxy.js and watchdog'
Copy-Item (Join-Path $scriptDir 'responses-proxy.js')          $proxyDest    -Force
Copy-Item (Join-Path $scriptDir 'Watchdog-CopilotServers.ps1') $watchdogDest -Force
Write-Ok 'Runtime files deployed.'

# ---------------------------------------------------------------------------
# 7. Boot launcher -> Startup folder
# ---------------------------------------------------------------------------
Write-Step 'Installing boot launcher (Startup folder)'
$bat = Join-Path $env:USERPROFILE 'StartCopilotAPI.bat'
@"
@echo off
REM Boot launcher: resident watchdog for copilot-api ($ApiPort) and responses-proxy ($ProxyPort).
start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%USERPROFILE%\.codex\Watchdog-CopilotServers.ps1" -ApiPort $ApiPort -ProxyPort $ProxyPort
"@ | Set-Content -Path $bat -Encoding ASCII
$startup = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\Startup'
Copy-Item $bat (Join-Path $startup 'StartCopilotAPI.bat') -Force
Write-Ok 'Boot launcher installed.'

# ---------------------------------------------------------------------------
# 8. Persist API-key env (Codex login bypass, part 1)
# ---------------------------------------------------------------------------
Write-Step 'Persisting Codex API-key environment (login bypass)'
[Environment]::SetEnvironmentVariable('OPENAI_API_KEY','sk-dummy','User')
[Environment]::SetEnvironmentVariable('OPENAI_BASE_URL',"http://localhost:$ProxyPort/v1",'User')
$env:OPENAI_API_KEY  = 'sk-dummy'
$env:OPENAI_BASE_URL = "http://localhost:$ProxyPort/v1"
Write-Ok 'Env vars persisted.'

if ($NoStart) {
  Write-Warn2 'NoStart set: skipping service start, GitHub auth, and auth.json write.'
  Write-Warn2 'Run again without -NoStart to finish (copilot-api must be up to write auth.json).'
  return
}

# ---------------------------------------------------------------------------
# 9. Start watchdog (brings up 4141 + 4142)
# ---------------------------------------------------------------------------
Write-Step 'Starting resident watchdog'
Start-Process powershell.exe -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-WindowStyle','Hidden','-File',$watchdogDest,'-ApiPort',"$ApiPort",'-ProxyPort',"$ProxyPort"
Write-Ok 'Watchdog launched.'

# ---------------------------------------------------------------------------
# 10. Wait for 4141; it may require GitHub device authorization on first run.
# ---------------------------------------------------------------------------
Write-Step "Waiting for copilot-api on $ApiPort (first run needs GitHub device auth)"
Write-Warn2 'If copilot-api is not yet authorized, open its hidden window OR run:'
Write-Warn2 "    npx copilot-api@latest start --port $ApiPort"
Write-Warn2 'then enter the printed device code at https://github.com/login/device'

$deadline = (Get-Date).AddSeconds(120)
do {
  try { $up4141 = [bool](Get-NetTCPConnection -State Listen -LocalPort $ApiPort -ErrorAction Stop) } catch { $up4141 = $false }
  if ($up4141) {
    try { $null = Invoke-RestMethod "http://localhost:$ApiPort/v1/models" -TimeoutSec 5; break } catch {}
  }
  Start-Sleep -Seconds 4
} while ((Get-Date) -lt $deadline)

# ---------------------------------------------------------------------------
# 11. Codex login bypass, part 2: write auth.json via API key
#     (env var alone does NOT skip the onboarding screen)
# ---------------------------------------------------------------------------
Write-Step 'Writing Codex auth.json (login bypass)'
try {
  'sk-dummy' | & $codexCmd login --with-api-key
  Write-Ok 'auth.json written (apikey mode).'
} catch {
  Write-Warn2 "codex login --with-api-key failed: $($_.Exception.Message)"
  Write-Warn2 'Re-run after copilot-api is authorized and listening.'
}

# ---------------------------------------------------------------------------
# 12. Health checks
# ---------------------------------------------------------------------------
Write-Step 'Health checks'
foreach ($p in @($ApiPort,$ProxyPort)) {
  try {
    $c = (Invoke-RestMethod "http://localhost:$p/v1/models" -TimeoutSec 6).data.Count
    Write-Ok "Port $p OK (models=$c)"
  } catch {
    Write-Warn2 "Port $p not responding yet: $($_.Exception.Message)"
  }
}

Write-Host ''
Write-Host 'Done. Open a NEW terminal, then use: claude   or   codex' -ForegroundColor Green
Write-Host 'Model switching + usage: see README.md in this skill folder.' -ForegroundColor Green
