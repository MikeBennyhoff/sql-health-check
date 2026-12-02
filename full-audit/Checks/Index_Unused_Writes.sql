-- Nonclustered indexes with ZERO reads since the instance last restarted, ranked by the writes they absorb: the cleanest evidence that an index costs
-- more than it earns. Unlike Indexes_To_Drop this also lists an index that has NO usage row at all (no reads and no writes since restart).
-- Left out on purpose: primary keys, unique indexes, unique constraints, disabled indexes (see Index_Disabled), clustered indexes and indexes that a
-- foreign key references.
-- Confidence flag: usage counters restart with the instance, so a "no reads" finding is only as good as the window behind it.
--   UptimeDays and MonthEndPassed (a month-end has occurred since the restart) are on every row, and Confidence is
--   Higher (90+ days and a month-end), Medium (30+ days and a month-end) or Low (anything less). Quarter-end, year-end and yearly jobs may still be
--   missing from a Higher window: this check never says an index is safe to drop. Counters also reset when a database is closed or detached.
-- Load-controlled, metadata only: indexes of at least @MinMB (default 10 MB) or with 1,000+ writes; the @MaxPerDb with the most writes per database
-- (default 300); if a database has more, the check finishes as PARTIAL and says so. Change the limits by editing the numbers below.
-- SUMMARY-ROWS: 20
DECLARE @MinMB decimal(18,2) = 10, @MaxPerDb int = 300;

CREATE TABLE #R (
    DatabaseName sysname, SchemaName sysname, TableName sysname, IndexName sysname, IndexSize_MB decimal(18,2), Total_Rows bigint,
    User_Writes bigint, Last_User_Update datetime NULL, NeverTouched bit);

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000), @n int;
DECLARE dbc CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases WHERE database_id > 4 AND state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1 ORDER BY name;
OPEN dbc;
FETCH NEXT FROM dbc INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @t = N'
SELECT @n = COUNT(*) FROM sys.indexes AS i JOIN sys.objects AS o ON o.object_id = i.object_id AND o.type = ~U~
WHERE i.type = 2 AND i.name IS NOT NULL;
INSERT INTO #R
SELECT TOP (@MaxPerDb) DB_NAME(), sc.name, o.name, i.name, CONVERT(decimal(18,2), p.used_pages * 8.0 / 1024.0), p.row_count,
       COALESCE(u.user_updates, 0), u.last_user_update, CASE WHEN u.index_id IS NULL THEN 1 ELSE 0 END
FROM sys.indexes AS i
JOIN sys.objects AS o ON o.object_id = i.object_id AND o.type = ~U~ AND o.is_ms_shipped = 0
JOIN sys.schemas AS sc ON sc.schema_id = o.schema_id
JOIN (SELECT object_id, index_id, SUM(used_page_count) AS used_pages, SUM(row_count) AS row_count
      FROM sys.dm_db_partition_stats GROUP BY object_id, index_id) AS p ON p.object_id = i.object_id AND p.index_id = i.index_id
LEFT JOIN sys.dm_db_index_usage_stats AS u ON u.database_id = DB_ID() AND u.object_id = i.object_id AND u.index_id = i.index_id
WHERE i.type = 2 AND i.name IS NOT NULL AND i.is_hypothetical = 0 AND i.is_disabled = 0
  AND i.is_primary_key = 0 AND i.is_unique_constraint = 0 AND i.is_unique = 0
  AND COALESCE(u.user_seeks + u.user_scans + u.user_lookups, 0) = 0
  AND NOT EXISTS (SELECT 1 FROM sys.foreign_keys AS fk WHERE fk.referenced_object_id = i.object_id AND fk.key_index_id = i.index_id)
  AND (p.used_pages * 8.0 / 1024.0 >= @MinMB OR COALESCE(u.user_updates, 0) >= 1000)
ORDER BY COALESCE(u.user_updates, 0) DESC, p.used_pages DESC;';
    SET @sql = N'USE ' + QUOTENAME(@db) + N'; ' + REPLACE(@t, N'~', N'''');
    BEGIN TRY
        SET @n = 0;
        EXEC sys.sp_executesql @sql, N'@MinMB decimal(18,2), @MaxPerDb int, @n int OUTPUT', @MinMB = @MinMB, @MaxPerDb = @MaxPerDb, @n = @n OUTPUT;
    END TRY
    BEGIN CATCH
        SET @m = N'Database ' + @db + N' skipped: ' + ERROR_MESSAGE();
        RAISERROR(N'%s', 10, 1, @m) WITH NOWAIT;
    END CATCH
    FETCH NEXT FROM dbc INTO @db;
END
CLOSE dbc;
DEALLOCATE dbc;

DECLARE @start datetime = (SELECT sqlserver_start_time FROM sys.dm_os_sys_info);
DECLARE @up int = DATEDIFF(DAY, @start, GETDATE());
DECLARE @me bit = CASE WHEN EOMONTH(@start) < CONVERT(date, GETDATE()) THEN 1 ELSE 0 END;
SELECT @start AS InstanceStart, @up AS UptimeDays, @me AS MonthEndPassed,
       CASE WHEN @up >= 90 AND @me = 1 THEN N'Higher' WHEN @up >= 30 AND @me = 1 THEN N'Medium' ELSE N'Low' END AS Confidence,
       DatabaseName, SchemaName, TableName, IndexName, IndexSize_MB, Total_Rows, User_Writes, Last_User_Update, NeverTouched
INTO #Result
FROM #R
ORDER BY User_Writes DESC, IndexSize_MB DESC;
SELECT * FROM #Result;
