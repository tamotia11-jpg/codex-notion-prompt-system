param(
  [ValidateSet("start", "stop", "status", "run")]
  [string]$Command = "start"
)

$ErrorActionPreference = "Stop"

$root = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$stateDir = Join-Path $root ".state"
$logDir = Join-Path $root ".logs"
$pidFile = Join-Path $stateDir "daemon-supervisor.pid"
$logFile = Join-Path $logDir "daemon-supervisor.log"
$daemon = Join-Path $root "codex-notion-daemon.cmd"

function Ensure-Dirs {
  New-Item -ItemType Directory -Force -Path $stateDir | Out-Null
  New-Item -ItemType Directory -Force -Path $logDir | Out-Null
}

function Add-SupervisorLog {
  param([string]$Message)
  Ensure-Dirs
  Add-Content -LiteralPath $logFile -Value "[$(Get-Date -Format o)] $Message" -ErrorAction SilentlyContinue
}

function Get-SupervisorProcess {
  if (-not (Test-Path -LiteralPath $pidFile)) { return $null }
  $pidText = (Get-Content -LiteralPath $pidFile -Raw).Trim()
  if (-not $pidText) { return $null }

  try {
    $process = Get-Process -Id ([int]$pidText) -ErrorAction Stop
  if ($process.Id -eq $PID) { return $null }
    if ($process.HasExited) { return $null }
    return $process
  } catch {
    return $null
  }
}

function Start-Supervisor {
  Ensure-Dirs
  $existing = Get-SupervisorProcess
  if ($existing) {
    Write-Output "Supervisor already running. PID=$($existing.Id)"
    return
  }

  $process = Start-Process `
    -FilePath "powershell.exe" `
    -ArgumentList @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", (Join-Path $PSScriptRoot "codex-notion-supervisor.ps1"), "run") `
    -WorkingDirectory $root `
    -WindowStyle Hidden `
    -PassThru

  Set-Content -LiteralPath $pidFile -Value $process.Id -Encoding ASCII
  Start-Sleep -Seconds 5

  $running = Get-SupervisorProcess
  if (-not $running) {
    try {
      $process.Refresh()
      if (-not $process.HasExited) { $running = $process }
    } catch {}
  }
  if ($running) {
    Write-Output "Supervisor running. PID=$($running.Id)"
    Write-Output "Log: $logFile"
  } else {
    Write-Output "Supervisor did not stay running. Log: $logFile"
    if (Test-Path -LiteralPath $logFile) { Get-Content -LiteralPath $logFile -Tail 20 }
    exit 1
  }
}

function Stop-Supervisor {
  $process = Get-SupervisorProcess
  if ($process) {
    Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
    Write-Output "Stopped supervisor. PID=$($process.Id)"
  } else {
    Write-Output "Supervisor is not running."
  }

  Remove-Item -LiteralPath $pidFile -Force -ErrorAction SilentlyContinue
  & $daemon stop
}

function Show-SupervisorStatus {
  $process = Get-SupervisorProcess
  if ($process) {
    Write-Output "Supervisor running. PID=$($process.Id)"
  } else {
    Write-Output "Supervisor is not running."
  }

  & $daemon status
}

function Run-Supervisor {
  Ensure-Dirs
  Set-Content -LiteralPath $pidFile -Value $PID -Encoding ASCII
  Add-SupervisorLog "Supervisor loop started. PID=$PID"

  while ($true) {
    try {
      $output = & $daemon start 2>&1
      Add-SupervisorLog (($output | Out-String).TrimEnd())
    } catch {
      Add-SupervisorLog "ERROR $($_.Exception.Message)"
    }

    Start-Sleep -Seconds 30
  }
}

switch ($Command) {
  "start" { Start-Supervisor }
  "stop" { Stop-Supervisor }
  "status" { Show-SupervisorStatus }
  "run" { Run-Supervisor }
}
