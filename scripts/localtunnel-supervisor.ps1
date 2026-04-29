param(
  [int]$Port = 8787,
  [string]$Subdomain = "codex-notion-local",
  [int]$HealthSeconds = 20
)

$ErrorActionPreference = "Continue"

$root = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$logDir = Join-Path $root ".logs"
$stateDir = Join-Path $root ".state"
$outFile = Join-Path $logDir "localtunnel.out"
$errFile = Join-Path $logDir "localtunnel.err"
$supervisorLog = Join-Path $logDir "localtunnel-supervisor.log"
$urlFile = Join-Path $stateDir "localtunnel-url.txt"
$pidFile = Join-Path $stateDir "localtunnel-child.pid"
$expectedUrl = "https://$Subdomain.loca.lt"

New-Item -ItemType Directory -Force -Path $logDir,$stateDir | Out-Null

function Add-SupervisorLog {
  param([string]$Message)
  Add-Content -LiteralPath $supervisorLog -Value "[$(Get-Date -Format o)] $Message"
}

function Stop-LocalTunnelProcesses {
  $currentPid = $PID
  $processes = Get-CimInstance Win32_Process | Where-Object {
    $_.ProcessId -ne $currentPid -and
    ($_.CommandLine -like '*localtunnel*' -or $_.CommandLine -like '*codex-notion-tunnel*') -and
    $_.CommandLine -notlike '*localtunnel-supervisor*'
  }

  foreach ($process in $processes) {
    Stop-Process -Id $process.ProcessId -Force -ErrorAction SilentlyContinue
  }
}

function Start-LocalTunnel {
  Remove-Item -LiteralPath $outFile,$errFile,$urlFile -Force -ErrorAction SilentlyContinue
  Add-SupervisorLog "Starting LocalTunnel on port $Port with subdomain $Subdomain"

  $process = Start-Process `
    -FilePath "npx.cmd" `
    -ArgumentList @("--yes", "localtunnel", "--port", "$Port", "--subdomain=$Subdomain") `
    -WorkingDirectory $root `
    -RedirectStandardOutput $outFile `
    -RedirectStandardError $errFile `
    -WindowStyle Hidden `
    -PassThru

  Set-Content -LiteralPath $pidFile -Value $process.Id -Encoding ASCII
  return $process
}

function Wait-ForTunnelUrl {
  param([int]$TimeoutSeconds = 45)

  $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
  while ((Get-Date) -lt $deadline) {
    if (Test-Path -LiteralPath $outFile) {
      $text = Get-Content -LiteralPath $outFile -Raw
      $match = [regex]::Match($text, 'https://\S+')
      if ($match.Success) {
        Set-Content -LiteralPath $urlFile -Value $match.Value -Encoding ASCII
        Add-SupervisorLog "LocalTunnel URL: $($match.Value)"
        return $match.Value
      }
    }
    Start-Sleep -Seconds 1
  }

  Add-SupervisorLog "Timed out waiting for LocalTunnel URL"
  return ""
}

function Test-PublicHealth {
  try {
    $result = Invoke-RestMethod -Uri "$expectedUrl/health" -Method GET -TimeoutSec 10
    return [bool]($result.ok)
  } catch {
    Add-SupervisorLog "Health check failed: $($_.Exception.Message)"
    return $false
  }
}

Stop-LocalTunnelProcesses

while ($true) {
  $child = Start-LocalTunnel
  $url = Wait-ForTunnelUrl
  if (-not $url) {
    Stop-LocalTunnelProcesses
    Start-Sleep -Seconds 5
    continue
  }

  if ($url -ne $expectedUrl) {
    Add-SupervisorLog "Unexpected LocalTunnel URL '$url'; expected '$expectedUrl'. Restarting."
    Stop-LocalTunnelProcesses
    Start-Sleep -Seconds 5
    continue
  }

  $failures = 0
  while ($true) {
    Start-Sleep -Seconds $HealthSeconds

    try {
      $child.Refresh()
      if ($child.HasExited) {
        Add-SupervisorLog "LocalTunnel process exited with code $($child.ExitCode). Restarting."
        break
      }
    } catch {
      Add-SupervisorLog "Could not refresh LocalTunnel process. Restarting."
      break
    }

    if (Test-PublicHealth) {
      $failures = 0
      continue
    }

    $failures += 1
    if ($failures -ge 2) {
      Add-SupervisorLog "Public health failed $failures times. Restarting LocalTunnel."
      Stop-LocalTunnelProcesses
      break
    }
  }

  Start-Sleep -Seconds 5
}
