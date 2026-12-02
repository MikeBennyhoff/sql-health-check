-- The most recent backup of each type for every database, from the backup history in msdb.
-- A database or type with no row has no backup recorded on this server. Read-only.
WITH Ranked AS
(
    SELECT b.database_name, b.type, b.backup_start_date, b.backup_finish_date, b.backup_size,
           ROW_NUMBER() OVER (PARTITION BY b.database_name, b.type ORDER BY b.backup_start_date DESC, b.backup_set_id DESC) AS Newest
    FROM msdb.dbo.backupset AS b
    INNER JOIN sys.databases AS d ON d.name = b.database_name
)
SELECT r.database_name,
       CASE r.type WHEN 'D' THEN 'Database' WHEN 'I' THEN 'Differential Database' WHEN 'L' THEN 'Log'
                   WHEN 'F' THEN 'File or Filegroup' WHEN 'G' THEN 'Differential File'
                   WHEN 'P' THEN 'Partial' WHEN 'Q' THEN 'Differential Partial' ELSE r.type END AS backup_type,
       CONVERT(varchar(19), r.backup_start_date, 120)                                          AS backup_start_date,
       RIGHT('0' + CAST(DATEDIFF(SECOND, r.backup_start_date, r.backup_finish_date) / 3600 AS varchar(10)),
             CASE WHEN DATEDIFF(SECOND, r.backup_start_date, r.backup_finish_date) >= 360000 THEN 3 ELSE 2 END)
       + ':' + RIGHT('0' + CAST(DATEDIFF(SECOND, r.backup_start_date, r.backup_finish_date) / 60 % 60 AS varchar(2)), 2)
       + ':' + RIGHT('0' + CAST(DATEDIFF(SECOND, r.backup_start_date, r.backup_finish_date) % 60 AS varchar(2)), 2) AS duration,
       CAST(r.backup_size / 1048576.0 AS decimal(18, 0))                                       AS backup_size_mb,
       DATEDIFF(DAY, r.backup_start_date, GETDATE())                                           AS days_ago
FROM Ranked AS r
WHERE r.Newest = 1
ORDER BY r.database_name, backup_type;
