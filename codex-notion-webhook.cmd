@echo off
setlocal
node "%~dp0scripts\notion-webhook-server.mjs" --config "%~dp0config.json"
exit /b %ERRORLEVEL%
