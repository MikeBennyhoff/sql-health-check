-- Average full backup size per database per month for the last 12 months (a growth trend without any extra monitoring).
-- Read-only.
-- SUMMARY-ROWS: 20
SELECT bs.database_name AS DatabaseName, DATEFROMPARTS(YEAR(bs.backup_start_date), MONTH(bs.backup_start_date), 1) AS MonthStart,
       CONVERT(decimal(18, 1), AVG(bs.backup_size) / 1048576.0) AS AvgFullBackupMB, CONVERT(decimal(18, 1), MAX(bs.backup_size) / 1048576.0) AS MaxFullBackupMB,
       COUNT(*) AS Backups
INTO #Result
FROM msdb.dbo.backupset AS bs
WHERE bs.type = 'D' AND bs.is_copy_only = 0 AND bs.backup_start_date >= DATEADD(MONTH, -12, GETDATE())
GROUP BY bs.database_name, DATEFROMPARTS(YEAR(bs.backup_start_date), MONTH(bs.backup_start_date), 1);

SELECT * FROM #Result;
