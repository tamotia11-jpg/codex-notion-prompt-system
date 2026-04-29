@echo off
setlocal
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\install-notion-prompt-mcp.ps1" %*
exit /b %ERRORLEVEL%
