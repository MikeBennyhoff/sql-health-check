@echo off
setlocal
cd /d "%~dp0"
rem Files that came from a zip or a download can be blocked; unblock them so PowerShell will run them.
powershell.exe -NoProfile -Command "Get-ChildItem -LiteralPath '%~dp0' -Recurse -File | Unblock-File" >nul 2>&1

echo.
echo  SQL Server audit: DEEPSCAN of every server in servers.txt.
echo  The bigger, slower scan of indexes and statistics: page-level index statistics, Query Store history, query plans, compression estimates.
echo  It only reads, but it adds load and can take a long time on a busy or very large server. Run it in a quiet window, AFTER the normal audit.
echo  It lists what it will run with an estimated time and asks you to type YES before it touches any server.
echo  The index diagnostic creates an open-source diagnostic procedure in tempdb for that one check and drops it straight afterwards. That is the only write.
echo.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Run-SqlAudit.ps1" -DeepScanOnly -InstallKitToTempdb

echo.
if not defined SQLAUDIT_NOPAUSE pause
