param(
  [switch]$Once,
  [switch]$Doctor,
  [switch]$Help,
  [string]$Config = (Join-Path $PSScriptRoot "..\config.json")
)

$ErrorActionPreference = "Stop"

& (Join-Path $PSScriptRoot "env.ps1") -Root (Resolve-Path (Join-Path $PSScriptRoot "..")).Path

if (-not (Get-Command node -ErrorAction SilentlyContinue)) {
  throw "Node.js is required. Install Node.js and make sure node is on PATH."
}

if (-not (Get-Command codex -ErrorAction SilentlyContinue)) {
  throw "codex.exe was not found on PATH."
}

if (-not $env:CODEX_COMMAND) {
  $codexCommand = Get-Command codex -ErrorAction SilentlyContinue
  if ($codexCommand -and $codexCommand.Source) {
    $env:CODEX_COMMAND = $codexCommand.Source
  }
}

if (-not $env:NOTION_TOKEN) {
  $userToken = [Environment]::GetEnvironmentVariable("NOTION_TOKEN", "User")
  if ($userToken) {
    $env:NOTION_TOKEN = $userToken
  } else {
    Write-Warning "NOTION_TOKEN is not set. Create a Notion integration, share the parent page with it, then set `$env:NOTION_TOKEN."
  }
}

$resolvedConfig = Resolve-Path -LiteralPath $Config
$bridgeScript = Join-Path $PSScriptRoot "codex-notion-bridge.ps1"

if ($Doctor) {
  & $bridgeScript -Config $resolvedConfig.Path -Command "doctor"
  exit $LASTEXITCODE
} elseif ($Help) {
  & $bridgeScript -Config $resolvedConfig.Path -Command "help"
  exit $LASTEXITCODE
} elseif ($Once) {
  & $bridgeScript -Config $resolvedConfig.Path -Command "once"
  exit $LASTEXITCODE
} else {
  & $bridgeScript -Config $resolvedConfig.Path -Command "watch"
  exit $LASTEXITCODE
}
