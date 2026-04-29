param(
  [string]$Name = "notion-prompt",
  [string]$Launcher = (Join-Path (Split-Path -Parent $PSScriptRoot) "notion-prompt-mcp.cmd")
)

$ErrorActionPreference = "Stop"

if (-not (Get-Command codex -ErrorAction SilentlyContinue)) {
  throw "codex.exe was not found on PATH."
}

if (-not (Test-Path -LiteralPath $Launcher)) {
  throw "MCP launcher not found: $Launcher"
}

codex mcp remove $Name 2>$null | Out-Null
codex mcp add $Name -- $Launcher

Write-Output "Installed Codex MCP server: $Name"
Write-Output "Launcher: $Launcher"
Write-Output "Make sure NOTION_TOKEN is set in the environment used to launch Codex."
