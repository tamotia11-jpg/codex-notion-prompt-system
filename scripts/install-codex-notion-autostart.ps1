param(
  [switch]$Remove
)

$ErrorActionPreference = "Stop"

$root = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$startupDir = [Environment]::GetFolderPath("Startup")
$shortcutPath = Join-Path $startupDir "Codex Notion Prompt System.lnk"
$supervisor = Join-Path $root "codex-notion-supervisor.cmd"

if ($Remove) {
  Remove-Item -LiteralPath $shortcutPath -Force -ErrorAction SilentlyContinue
  Write-Output "Removed auto-start shortcut: $shortcutPath"
  exit 0
}

if (-not (Test-Path -LiteralPath $supervisor)) {
  throw "Supervisor launcher not found: $supervisor"
}

$shell = New-Object -ComObject WScript.Shell
$shortcut = $shell.CreateShortcut($shortcutPath)
$shortcut.TargetPath = $supervisor
$shortcut.Arguments = ""
$shortcut.WorkingDirectory = $root
$shortcut.WindowStyle = 7
$shortcut.Description = "Keep the Codex Notion Prompt System webhook receiver and fixed tunnel running at Windows login."
$shortcut.Save()

Write-Output "Installed auto-start shortcut: $shortcutPath"
