# Resident watchdog for local Copilot bridge services.
# Keeps copilot-api and responses-proxy alive; auto-restarts on port drop.
# Ports are configurable; Node.js is auto-detected (no hardcoded user path).

param(
  [int] $ApiPort   = 4141,
  [int] $ProxyPort = 4142
)

$ErrorActionPreference = 'Continue'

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

$nodeDir = Find-NodeDir
if ($nodeDir) { $env:Path = "$nodeDir;$env:Path" }
$npxCmd      = if ($nodeDir) { Join-Path $nodeDir 'npx.cmd' }  else { 'npx.cmd' }
$nodeExe     = if ($nodeDir) { Join-Path $nodeDir 'node.exe' } else { 'node.exe' }
$proxyScript = Join-Path $env:USERPROFILE '.codex\responses-proxy.js'

$logDir = Join-Path $env:USERPROFILE '.local\share\copilot-api\logs'
New-Item -ItemType Directory -Path $logDir -Force | Out-Null
$watchdogLog = Join-Path $logDir 'watchdog.log'

function Write-Log([string]$msg) {
  $line = "{0}  {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $msg
  Add-Content -Path $watchdogLog -Value $line
}

function Test-Port([int]$port) {
  try {
    $conn = Get-NetTCPConnection -State Listen -LocalPort $port -ErrorAction Stop
    return [bool]$conn
  } catch {
    return $false
  }
}

function Start-CopilotApi {
  Write-Log "Starting copilot-api on $ApiPort..."
  Start-Process -WindowStyle Hidden -FilePath $npxCmd `
    -ArgumentList 'copilot-api@latest', 'start', '--port', "$ApiPort"
}

function Start-Proxy {
  Write-Log "Starting responses-proxy on $ProxyPort..."
  $env:COPILOT_API_PORT = "$ApiPort"
  $env:PROXY_PORT       = "$ProxyPort"
  Start-Process -WindowStyle Hidden -FilePath $nodeExe -ArgumentList $proxyScript
}

Write-Log "=== Watchdog started (api=$ApiPort proxy=$ProxyPort) ==="

while ($true) {
  if (-not (Test-Port $ApiPort)) {
    Start-CopilotApi
    # Give copilot-api time to authenticate/start before proxy depends on it.
    Start-Sleep -Seconds 8
  }

  if (-not (Test-Port $ProxyPort)) {
    Start-Proxy
    Start-Sleep -Seconds 3
  }

  Start-Sleep -Seconds 15
}
