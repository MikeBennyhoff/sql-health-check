@echo off
setlocal
cd /d "%~dp0"
rem Files that came from a zip or a download can be blocked; unblock them so PowerShell will run them.
powershell.exe -NoProfile -Command "Get-ChildItem -LiteralPath '%~dp0' -Recurse -File | Unblock-File" >nul 2>&1

echo.
echo  SHOW EVERY QUERY
echo  ----------------
echo  Writes every SQL statement the full audit would send to your server into one readable .sql file
echo  and opens it in Notepad. It connects to nothing and runs nothing.
echo.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Run-SqlAudit.ps1" -ShowQueries

echo.
echo  You can close this window now.
pause >nul
