@echo off
setlocal
cd /d "%~dp0"
if not exist ".logs" mkdir ".logs"
if not exist ".state" mkdir ".state"
if "%CODEX_NOTION_TUNNEL_SUBDOMAIN%"=="" set "CODEX_NOTION_TUNNEL_SUBDOMAIN=codex-notion-local"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\localtunnel-supervisor.ps1" -Port 8787 -Subdomain "%CODEX_NOTION_TUNNEL_SUBDOMAIN%"
exit /b %ERRORLEVEL%
