@echo off
setlocal
cd /d "%~dp0"
rem Files that came from a zip or a download can be blocked; unblock them so PowerShell will run them.
powershell.exe -NoProfile -Command "Get-ChildItem -LiteralPath '%~dp0' -Recurse -File | Unblock-File" >nul 2>&1

rem Connects to every server in servers.txt, shows version / edition / sysadmin, runs no checks.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Run-SqlAudit.ps1" -TestConnection
echo.
if not defined SQLAUDIT_NOPAUSE pause
