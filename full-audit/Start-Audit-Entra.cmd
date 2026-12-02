@echo off
setlocal
cd /d "%~dp0"
rem Files that came from a zip or a download can be blocked; unblock them so PowerShell will run them.
powershell.exe -NoProfile -Command "Get-ChildItem -LiteralPath '%~dp0' -Recurse -File | Unblock-File" >nul 2>&1

rem Same FULL RUN as Start-Audit.cmd, but signs in with a Microsoft Entra account and password (asks for them; nothing is saved).
rem For Azure SQL Managed Instance, which has no Windows logins. An account that must use MFA cannot be used: use Start-Audit-SqlLogin.cmd with a SQL login instead.
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "& '%~dp0Run-SqlAudit.ps1' -IncludeOptIn Server_Health_Deep,Index_Health_Check,Query_Cache_Check,Backup_Risk_Check,Deadlock_Check,Memory_Per_Database -InstallKitToTempdb -Authentication EntraPassword -SqlCredential (Get-Credential -Message 'Microsoft Entra account (name@company.com) and password')"
echo.
if not defined SQLAUDIT_NOPAUSE pause
