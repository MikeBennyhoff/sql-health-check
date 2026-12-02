-- OPT-IN: slow on big-memory servers (it walks the whole buffer pool). Off unless run with -IncludeOptIn Memory_Per_Database (Start-Audit.cmd does).
-- How much of the buffer pool (data cache) each database holds. A buffer pool page is 8 KB.
-- Reads sys.dm_os_buffer_descriptors: expect several seconds on a server with 100+ GB of memory. Use -Skip Memory_Per_Database to leave it out.
-- SUMMARY-ROWS: 10
SELECT CASE b.database_id WHEN 32767 THEN N'Resource database' ELSE ISNULL(DB_NAME(b.database_id), N'database id ' + CAST(b.database_id AS nvarchar(10))) END AS DatabaseName,
       COUNT_BIG(*)                                                                     AS CachedPages,
       CAST(COUNT_BIG(*) / 128.0 AS decimal(18, 1))                                     AS CachedMB,
       CAST(100.0 * COUNT_BIG(*) / SUM(COUNT_BIG(*)) OVER () AS decimal(6, 2))          AS PercentOfCache
FROM sys.dm_os_buffer_descriptors AS b
GROUP BY b.database_id
ORDER BY CachedPages DESC;
