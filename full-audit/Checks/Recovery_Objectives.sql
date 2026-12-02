-- Recovery objectives per database: how much data could be lost (the longest gap between log backups in the last 7 days, or the age of the
-- last full backup in the simple recovery model), how long a restore is likely to take (the last full backup's own run time as a guide), and
-- whether this server's history shows a restore ever being done. Backup history lives on the server that took the backups; in an availability
-- group the backups may be taken on another server, so a missing value here is "not seen on this server".
-- Read-only.
-- SUMMARY-ROWS: 30
WITH lastfull AS (
    SELECT database_name, backup_start_date, backup_finish_date, backup_size,
           ROW_NUMBER() OVER (PARTITION BY database_name ORDER BY backup_finish_date DESC) AS rn
    FROM msdb.dbo.backupset WHERE type = 'D'),
logs AS (
    SELECT database_name, backup_finish_date,
           LAG(backup_finish_date) OVER (PARTITION BY database_name ORDER BY backup_finish_date) AS prev
    FROM msdb.dbo.backupset WHERE type = 'L' AND backup_finish_date >= DATEADD(DAY, -7, GETDATE())),
gaps AS (
    SELECT database_name, MAX(DATEDIFF(MINUTE, prev, backup_finish_date)) AS max_gap, COUNT(*) AS n
    FROM logs GROUP BY database_name),
rest AS (
    SELECT destination_database_name AS dbn, COUNT(*) AS n, MAX(restore_date) AS last_restore
    FROM msdb.dbo.restorehistory WHERE restore_date >= DATEADD(DAY, -365, GETDATE())
    GROUP BY destination_database_name)
SELECT d.name AS DatabaseName, d.recovery_model_desc AS RecoveryModel,
       lf.backup_finish_date AS LastFullBackup,
       CONVERT(decimal(12, 1), lf.backup_size / 1073741824.0) AS LastFullSizeGB,
       DATEDIFF(MINUTE, lf.backup_start_date, lf.backup_finish_date) AS LastFullRunMinutes,
       g.max_gap AS LongestLogGapMinutes7d, ISNULL(g.n, 0) AS LogBackups7d,
       CASE WHEN d.recovery_model_desc = 'SIMPLE' THEN DATEDIFF(MINUTE, lf.backup_finish_date, GETDATE()) ELSE g.max_gap END AS DataLossWindowMinutes,
       ISNULL(r.n, 0) AS RestoresLast365d, r.last_restore AS LastRestore
INTO #Result
FROM sys.databases AS d
LEFT JOIN lastfull AS lf ON lf.database_name = d.name AND lf.rn = 1
LEFT JOIN gaps AS g ON g.database_name = d.name
LEFT JOIN rest AS r ON r.dbn = d.name
WHERE d.database_id > 4 AND d.source_database_id IS NULL AND d.state_desc = 'ONLINE';

SELECT * FROM #Result ORDER BY DataLossWindowMinutes DESC, DatabaseName;
