-- Restores in the last 90 days (proof backups can be restored) and gaps in the log backup chain in the last 14 days.
-- Read-only.
-- SUMMARY-ROWS: 20
CREATE TABLE #Result (Kind varchar(30), DatabaseName sysname, EventTime datetime NULL, Detail nvarchar(400), InAvailabilityGroup bit NULL);

INSERT INTO #Result
SELECT 'Restore (last 90 days)', r.destination_database_name, MAX(r.restore_date), CONVERT(nvarchar(20), COUNT(*)) + N' restore(s)', NULL
FROM msdb.dbo.restorehistory AS r
WHERE r.restore_date >= DATEADD(DAY, -90, GETDATE())
GROUP BY r.destination_database_name;

WITH L AS (
    SELECT bs.database_name, bs.backup_start_date, bs.first_lsn, bs.last_lsn,
           LAG(bs.last_lsn) OVER (PARTITION BY bs.database_name ORDER BY bs.backup_start_date, bs.last_lsn) AS prev_last_lsn
    FROM msdb.dbo.backupset AS bs
    WHERE bs.type = 'L' AND bs.backup_start_date >= DATEADD(DAY, -14, GETDATE()))
INSERT INTO #Result
SELECT 'Log chain gap', L.database_name, L.backup_start_date,
       N'This log backup starts at LSN ' + CONVERT(nvarchar(40), L.first_lsn) + N' but the previous one ended at ' + CONVERT(nvarchar(40), L.prev_last_lsn)
       + N'. In an availability group the other replica may hold the missing backup.',
       CASE WHEN d.group_database_id IS NOT NULL THEN 1 ELSE 0 END
FROM L
LEFT JOIN sys.databases AS d ON d.name = L.database_name
WHERE L.prev_last_lsn IS NOT NULL AND L.first_lsn <> L.prev_last_lsn;

SELECT * FROM #Result;
