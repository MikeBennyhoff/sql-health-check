-- Is a database used? For every user database: when a user last read or wrote a table, whether anyone is connected to it now, and how
-- much file activity it had, all since SQL Server last started (the counters reset at a restart, so read UptimeDays first).
-- Read-only. A database with no user reads or writes and no connection since a long uptime is a candidate to retire, move or check with its owner.
-- Not seen from here: databases used only through stored procedures that touch no table, and work done before the last restart.
-- SUMMARY-ROWS: 30
SELECT d.name AS DatabaseName, d.state_desc AS State, d.create_date AS CreateDate,
       CAST(ISNULL(sz.size_gb, 0) AS decimal(12,2)) AS SizeGB,
       si.sqlserver_start_time AS ServerStartTime,
       DATEDIFF(DAY, si.sqlserver_start_time, GETDATE()) AS UptimeDays,
       u.last_read AS LastUserRead, u.last_write AS LastUserWrite,
       ISNULL(s.sessions_now, 0) AS SessionsNow,
       ISNULL(io.reads_n, 0) AS FileReads, ISNULL(io.writes_n, 0) AS FileWrites,
       b.last_full AS LastFullBackup,
       CASE WHEN d.state_desc <> 'ONLINE' THEN 'Not online'
            WHEN u.last_read IS NULL AND u.last_write IS NULL AND ISNULL(s.sessions_now, 0) = 0 THEN 'No user activity seen'
            WHEN u.last_write IS NULL AND ISNULL(s.sessions_now, 0) = 0 THEN 'Read only use'
            ELSE 'In use' END AS Verdict
INTO #Result
FROM sys.databases AS d
CROSS JOIN sys.dm_os_sys_info AS si
OUTER APPLY (SELECT SUM(CAST(size AS bigint)) * 8 / 1048576.0 AS size_gb FROM sys.master_files WHERE database_id = d.database_id) AS sz
OUTER APPLY (SELECT MAX(x.lr) AS last_read, MAX(x.lw) AS last_write
             FROM (SELECT (SELECT MAX(v) FROM (VALUES (last_user_seek), (last_user_scan), (last_user_lookup)) AS t(v)) AS lr, last_user_update AS lw
                   FROM sys.dm_db_index_usage_stats WHERE database_id = d.database_id) AS x) AS u
OUTER APPLY (SELECT COUNT(*) AS sessions_now FROM sys.dm_exec_sessions WHERE database_id = d.database_id AND is_user_process = 1) AS s
OUTER APPLY (SELECT SUM(num_of_reads) AS reads_n, SUM(num_of_writes) AS writes_n FROM sys.dm_io_virtual_file_stats(d.database_id, NULL)) AS io
OUTER APPLY (SELECT MAX(backup_finish_date) AS last_full FROM msdb.dbo.backupset WHERE database_name = d.name AND type = 'D') AS b
WHERE d.database_id > 4 AND d.source_database_id IS NULL;

SELECT * FROM #Result ORDER BY CASE Verdict WHEN 'No user activity seen' THEN 0 WHEN 'Not online' THEN 1 WHEN 'Read only use' THEN 2 ELSE 3 END, SizeGB DESC;
