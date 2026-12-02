@echo off
setlocal
cd /d "%~dp0"
rem Files that came from a zip or a download can be blocked; unblock them so PowerShell will run them.
powershell.exe -NoProfile -Command "Get-ChildItem -LiteralPath '%~dp0' -Recurse -File | Unblock-File" >nul 2>&1

echo.
echo  SQL Server audit with a ONE-PAGE SUMMARY: the same audit of every server in servers.txt as Start-Audit.cmd.
echo  When it finishes, a summary page opens in your browser. It shows how many problems were found with backups,
echo  with settings and security, with availability groups, and with space and speed, how serious they are, and what
echo  happens if they are not fixed. Nothing is sent anywhere and nothing is changed on any server.
echo  The deep checks create open-source diagnostic procedures in tempdb, one check at a time, and drop them
echo  straight afterwards. That is the only write.
echo.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Run-SqlAudit.ps1" -SummaryReport -IncludeOptIn Server_Health_Deep,Index_Health_Check,Query_Cache_Check,Backup_Risk_Check,Deadlock_Check,Memory_Per_Database,DD_QuickieStore,DD_Health_Deadlocks,DD_Pressure_Disk,DD_Pressure_Memory,DD_Pressure_Cpu -InstallKitToTempdb

echo.
if not defined SQLAUDIT_NOPAUSE pause
