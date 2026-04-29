@echo off
setlocal
if exist "%~dp0.env" (
  for /f "usebackq tokens=1,* delims==" %%A in ("%~dp0.env") do (
    if /I "%%A"=="NOTION_TOKEN" set "NOTION_TOKEN=%%B"
  )
)
node "%~dp0scripts\notion-prompt-mcp-server.mjs" --config "%~dp0config.json"
exit /b %ERRORLEVEL%
