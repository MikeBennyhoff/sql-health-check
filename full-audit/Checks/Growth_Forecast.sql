-- Disk growth forecast per drive: how fast the data is growing (the change in each database's full backup size over the last 180 days, spread over
-- the drives that hold its data files) against the free space on each drive, giving the months left at that pace.
-- A guide only: backup size follows the data, not the log or free space inside the files. Needs about 30 days of backup history on this server.
-- Read-only.
-- SUMMARY-ROWS: 20
WITH bk AS (
    SELECT database_name, backup_finish_date, backup_size,
           ROW_NUMBER() OVER (PARTITION BY database_name ORDER BY backup_finish_date ASC) AS rn_first,
           ROW_NUMBER() OVER (PARTITION BY database_name ORDER BY backup_finish_date DESC) AS rn_last
    FROM msdb.dbo.backupset WHERE type = 'D' AND backup_finish_date >= DATEADD(DAY, -180, GETDATE())),
gr AS (
    SELECT f.database_name, DATEDIFF(DAY, f.backup_finish_date, l.backup_finish_date) AS span_days,
           (l.backup_size - f.backup_size) / 1073741824.0 AS grew_gb
    FROM bk AS f JOIN bk AS l ON l.database_name = f.database_name AND l.rn_last = 1
    WHERE f.rn_first = 1),
dbmonth AS (
    SELECT database_name, grew_gb / (span_days / 30.4) AS gb_per_month, span_days FROM gr WHERE span_days >= 30),
vol AS (
    SELECT DB_NAME(mf.database_id) AS dbn, v.volume_mount_point AS drive,
           SUM(CAST(mf.size AS bigint)) AS pages
    FROM sys.master_files AS mf CROSS APPLY sys.dm_os_volume_stats(mf.database_id, mf.file_id) AS v
    WHERE mf.type = 0 GROUP BY mf.database_id, v.volume_mount_point),
volshare AS (
    SELECT dbn, drive, pages * 1.0 / NULLIF(SUM(pages) OVER (PARTITION BY dbn), 0) AS share FROM vol),
perdrive AS (
    SELECT s.drive, SUM(m.gb_per_month * s.share) AS gb_per_month, COUNT(DISTINCT s.dbn) AS dbs, MAX(m.span_days) AS span_days
    FROM volshare AS s JOIN dbmonth AS m ON m.database_name = s.dbn GROUP BY s.drive),
disks AS (
    SELECT DISTINCT v.volume_mount_point AS drive, v.total_bytes / 1073741824.0 AS total_gb, v.available_bytes / 1073741824.0 AS free_gb
    FROM sys.master_files AS mf CROSS APPLY sys.dm_os_volume_stats(mf.database_id, mf.file_id) AS v)
SELECT d.drive AS Drive, CONVERT(decimal(12, 1), d.total_gb) AS TotalGB, CONVERT(decimal(12, 1), d.free_gb) AS FreeGB,
       CONVERT(decimal(12, 2), p.gb_per_month) AS GrowthGBPerMonth,
       CASE WHEN p.gb_per_month > 0.05 THEN CONVERT(decimal(12, 1), d.free_gb / p.gb_per_month) END AS MonthsLeft,
       p.dbs AS DatabasesCounted, p.span_days AS HistoryDays
INTO #Result
FROM disks AS d LEFT JOIN perdrive AS p ON p.drive = d.drive;

SELECT * FROM #Result ORDER BY MonthsLeft, Drive;
