param(
  [ValidateSet("start", "stop", "status", "restart")]
  [string]$Command = "status"
)

$ErrorActionPreference = "Stop"

$root = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$stateDir = Join-Path $root ".state"
$logDir = Join-Path $root ".logs"
$tunnelSubdomain = if ($env:CODEX_NOTION_TUNNEL_SUBDOMAIN) { $env:CODEX_NOTION_TUNNEL_SUBDOMAIN } else { "codex-notion-local" }
$tunnelBaseUrl = "https://$tunnelSubdomain.loca.lt"

$services = @(
  @{
    Name = "webhook"
    Label = "Webhook receiver"
    Launcher = Join-Path $root "codex-notion-webhook.cmd"
    PidFile = Join-Path $stateDir "webhook.pid"
    LogFile = Join-Path $logDir "webhook-process.log"
    Health = "http://127.0.0.1:8787/health"
    ProcessPattern = "*notion-webhook-server.mjs*"
    RelatedPatterns = @("*notion-webhook-server.mjs*")
  },
  @{
    Name = "tunnel"
    Label = "Fixed LocalTunnel supervisor"
    Launcher = Join-Path $root "codex-notion-tunnel.cmd"
    PidFile = Join-Path $stateDir "tunnel-supervisor.pid"
    LogFile = Join-Path $logDir "tunnel-process.log"
    Health = "$tunnelBaseUrl/health"
    ProcessPattern = "*localtunnel-supervisor.ps1*"
    RelatedPatterns = @(
      "*localtunnel-supervisor.ps1*",
      "*localtunnel --port 8787 --subdomain=$tunnelSubdomain*",
      "*localtunnel*--port 8787*--subdomain=$tunnelSubdomain*"
    )
  }
)

function Ensure-Dirs {
  New-Item -ItemType Directory -Force -Path $stateDir | Out-Null
  New-Item -ItemType Directory -Force -Path $logDir | Out-Null
}

function Get-ServiceProcess {
  param($Service)

  if (Test-Path -LiteralPath $Service.PidFile) {
    $pidText = (Get-Content -LiteralPath $Service.PidFile -Raw).Trim()
    if ($pidText) {
      try {
        $process = Get-Process -Id ([int]$pidText) -ErrorAction Stop
        if (-not $process.HasExited) { return $process }
      } catch {}
    }
  }

  if ($Service.ProcessPattern) {
    $currentPid = $PID
    $match = Get-CimInstance Win32_Process | Where-Object {
      $_.ProcessId -ne $currentPid -and $_.CommandLine -like $Service.ProcessPattern
    } | Select-Object -First 1

    if ($match) {
      try {
        $process = Get-Process -Id ([int]$match.ProcessId) -ErrorAction Stop
        Set-Content -LiteralPath $Service.PidFile -Value $process.Id -Encoding ASCII
        return $process
      } catch {}
    }
  }

  return $null
}

function Test-Health {
  param($Service)

  try {
    $result = Invoke-RestMethod -Uri $Service.Health -Method GET -TimeoutSec 10
    return [bool]$result.ok
  } catch {
    return $false
  }
}

function Start-ServiceProcess {
  param($Service)

  Ensure-Dirs
  $existing = Get-ServiceProcess -Service $Service
  if ($existing) {
    Write-Output "$($Service.Label) already running. PID=$($existing.Id)"
    return
  }

  if (-not (Test-Path -LiteralPath $Service.Launcher)) {
    throw "$($Service.Label) launcher not found: $($Service.Launcher)"
  }

  Add-Content -LiteralPath $Service.LogFile -Value "[$(Get-Date -Format o)] Starting $($Service.Label)"
  $argumentList = "/c `"`"$($Service.Launcher)`" >> `"$($Service.LogFile)`" 2>>&1`""
  $process = Start-Process -FilePath "cmd.exe" -ArgumentList $argumentList -WorkingDirectory $root -WindowStyle Hidden -PassThru
  Set-Content -LiteralPath $Service.PidFile -Value $process.Id -Encoding ASCII
  Start-Sleep -Seconds 2

  $running = Get-ServiceProcess -Service $Service
  if ($running) {
    Write-Output "$($Service.Label) running. PID=$($running.Id)"
  } else {
    Write-Output "$($Service.Label) did not stay running. Log: $($Service.LogFile)"
    if (Test-Path -LiteralPath $Service.LogFile) {
      Get-Content -LiteralPath $Service.LogFile -Tail 20
    }
    exit 1
  }
}

function Stop-ServiceProcess {
  param($Service)

  $process = Get-ServiceProcess -Service $Service
  if (-not $process) {
    Remove-Item -LiteralPath $Service.PidFile -Force -ErrorAction SilentlyContinue
    Write-Output "$($Service.Label) is not running."
    return
  }

  Stop-Process -Id $process.Id -Force
  Stop-RelatedProcesses -Service $Service
  Remove-Item -LiteralPath $Service.PidFile -Force -ErrorAction SilentlyContinue
  Add-Content -LiteralPath $Service.LogFile -Value "[$(Get-Date -Format o)] Stopped $($Service.Label) PID=$($process.Id)" -ErrorAction SilentlyContinue
  Write-Output "Stopped $($Service.Label). PID=$($process.Id)"
}

function Stop-RelatedProcesses {
  param($Service)

  if (-not $Service.RelatedPatterns) { return }
  $currentPid = $PID
  $matches = Get-CimInstance Win32_Process | Where-Object {
    $process = $_
    $process.ProcessId -ne $currentPid -and (
      @($Service.RelatedPatterns) | Where-Object { $process.CommandLine -like $_ }
    )
  }

  foreach ($match in $matches) {
    Stop-Process -Id $match.ProcessId -Force -ErrorAction SilentlyContinue
  }
}

function Show-ServiceStatus {
  param($Service)

  $process = Get-ServiceProcess -Service $Service
  if ($process) {
    $health = if (Test-Health -Service $Service) { "healthy" } else { "starting/unhealthy" }
    Write-Output "$($Service.Label): running, PID=$($process.Id), $health"
    return
  }

  Write-Output "$($Service.Label): not running"
}

function Start-EventSystem {
  foreach ($service in $services) {
    Start-ServiceProcess -Service $service
  }
  Write-Output "Webhook URL: $tunnelBaseUrl/notion-webhook"
}

function Stop-EventSystem {
  foreach ($service in @($services | Sort-Object Name -Descending)) {
    Stop-ServiceProcess -Service $service
  }
}

function Show-EventStatus {
  foreach ($service in $services) {
    Show-ServiceStatus -Service $service
  }
  Write-Output "Webhook URL: $tunnelBaseUrl/notion-webhook"
}

switch ($Command) {
  "start" { Start-EventSystem }
  "stop" { Stop-EventSystem }
  "status" { Show-EventStatus }
  "restart" {
    Stop-EventSystem
    Start-EventSystem
  }
}
