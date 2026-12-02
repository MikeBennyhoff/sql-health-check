@echo off
setlocal
cd /d "%~dp0"
rem Files that came from a zip or a download can be blocked; unblock them so PowerShell will run them.
powershell.exe -NoProfile -Command "Get-ChildItem -LiteralPath '%~dp0' -Recurse -File | Unblock-File" >nul 2>&1

echo.
echo  SQL Server audit: FULL RUN of every server in servers.txt, one script, no menu.
echo  All checks on server 1, then server 2, and so on. Each server's files are saved as it finishes.
echo  The deep checks (server health scan, index, query-cache, backup and deadlock diagnostics, and the Query Store and pressure checks) are
echo  included. They create open-source diagnostic procedures in tempdb, one check at a time, and drop
echo  them straight afterwards. That is the only write.
echo.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Run-SqlAudit.ps1" -IncludeOptIn Server_Health_Deep,Index_Health_Check,Query_Cache_Check,Backup_Risk_Check,Deadlock_Check,Memory_Per_Database,DD_QuickieStore,DD_Health_Deadlocks,DD_Pressure_Disk,DD_Pressure_Memory,DD_Pressure_Cpu -InstallKitToTempdb

echo.
if not defined SQLAUDIT_NOPAUSE pause
