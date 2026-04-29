param(
  [string]$Config = (Join-Path $PSScriptRoot "..\config.json")
)

$ErrorActionPreference = "Stop"

& (Join-Path $PSScriptRoot "env.ps1") -Root (Resolve-Path (Join-Path $PSScriptRoot "..")).Path

if (-not $env:NOTION_TOKEN) {
  $userToken = [Environment]::GetEnvironmentVariable("NOTION_TOKEN", "User")
  if ($userToken) {
    $env:NOTION_TOKEN = $userToken
  }
}

node (Join-Path $PSScriptRoot "notion-prompt-mcp-server.mjs") --config $Config
exit $LASTEXITCODE
