-- OPT-IN: sp_BlitzBackups: worst-case data loss (RPO) and recovery time (RTO) per database from the last 7 days of backup history.
-- Runs where sp_BlitzBackups is installed in master, or with -InstallKitToTempdb (created in tempdb for this check only, then dropped).
-- Off unless run with -IncludeOptIn Backup_Risk_Check.
-- REQUIRES-PROC: sp_BlitzBackups
-- RESULT-SET: first
-- SUMMARY-ROWS: 20
EXEC dbo.sp_BlitzBackups @HoursBack = 168;
