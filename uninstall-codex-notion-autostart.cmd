@echo off
setlocal
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\install-codex-notion-autostart.ps1" -Remove
exit /b %ERRORLEVEL%
