-- Fill factor review, two opposite problems:
--   * "Low fill factor": an index with fill factor 1-79 leaves a fifth or more of every page empty (wasted space, memory and I/O on every scan);
--   * "Full pages, heavily written": fill factor 0 or 100 on an index with many writes, where every insert or update into a full page tends to
--     split it (page splits, fragmentation, log growth). Whether it actually splits is measured by the page-split check in DeepScan, not here.
-- Fill factor is a design setting, not a measurement: a "Full pages" row is a place to look, not proof of a problem.
-- Load-controlled, metadata only: indexes of at least @MinMB (default 10 MB); "heavily written" = @MinWrites (default 10,000) writes since the restart;
-- the @MaxPerDb largest per database (default 300); if a database has more, the check finishes as PARTIAL and says so.
-- SUMMARY-ROWS: 20
DECLARE @MinMB decimal(18,2) = 10, @MinWrites bigint = 10000, @MaxPerDb int = 300;

CREATE TABLE #R (
    DatabaseName sysname, SchemaName sysname, TableName sysname, IndexName sysname, IndexType nvarchar(60), Fill_Factor tinyint,
    IndexSize_MB decimal(18,2), User_Reads bigint, User_Writes bigint, Finding nvarchar(60));

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000), @n int;
DECLARE dbc CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases WHERE database_id > 4 AND state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1 ORDER BY name;
OPEN dbc;
FETCH NEXT FROM dbc INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @t = N'
SELECT TOP (@MaxPerDb) DB_NAME() AS d, sc.name AS s, o.name AS t, i.name AS i, i.type_desc AS ty, i.fill_factor AS ff,
       CONVERT(decimal(18,2), p.used_pages * 8.0 / 1024.0) AS mb,
       COALESCE(u.user_seeks + u.user_scans + u.user_lookups, 0) AS r, COALESCE(u.user_updates, 0) AS w,
       CASE WHEN i.fill_factor BETWEEN 1 AND 79 THEN N~Low fill factor (wastes space)~ ELSE N~Full pages, heavily written~ END AS f
INTO #X
FROM sys.indexes AS i
JOIN sys.objects AS o ON o.object_id = i.object_id AND o.type = ~U~ AND o.is_ms_shipped = 0
JOIN sys.schemas AS sc ON sc.schema_id = o.schema_id
JOIN (SELECT object_id, index_id, SUM(used_page_count) AS used_pages FROM sys.dm_db_partition_stats GROUP BY object_id, index_id) AS p
     ON p.object_id = i.object_id AND p.index_id = i.index_id
LEFT JOIN sys.dm_db_index_usage_stats AS u ON u.database_id = DB_ID() AND u.object_id = i.object_id AND u.index_id = i.index_id
WHERE i.index_id > 0 AND i.is_hypothetical = 0 AND i.name IS NOT NULL AND i.type IN (1, 2) AND p.used_pages * 8.0 / 1024.0 >= @MinMB
  AND (i.fill_factor BETWEEN 1 AND 79 OR (i.fill_factor IN (0, 100) AND COALESCE(u.user_updates, 0) >= @MinWrites))
ORDER BY p.used_pages DESC;
SELECT @n = @@ROWCOUNT;
INSERT INTO #R SELECT * FROM #X;';
    SET @sql = N'USE ' + QUOTENAME(@db) + N'; ' + REPLACE(@t, N'~', N'''');
    BEGIN TRY
        SET @n = 0;
        EXEC sys.sp_executesql @sql, N'@MinMB decimal(18,2), @MinWrites bigint, @MaxPerDb int, @n int OUTPUT', @MinMB = @MinMB, @MinWrites = @MinWrites, @MaxPerDb = @MaxPerDb, @n = @n OUTPUT;
        IF @n >= @MaxPerDb
        BEGIN
            SET @m = N'Database ' + @db + N' has at least ' + CONVERT(nvarchar(20), @MaxPerDb) + N' indexes to review; only the ' + CONVERT(nvarchar(20), @MaxPerDb) + N' largest were listed.';
            RAISERROR(N'%s', 10, 1, @m) WITH NOWAIT;
        END
    END TRY
    BEGIN CATCH
        SET @m = N'Database ' + @db + N' skipped: ' + ERROR_MESSAGE();
        RAISERROR(N'%s', 10, 1, @m) WITH NOWAIT;
    END CATCH
    FETCH NEXT FROM dbc INTO @db;
END
CLOSE dbc;
DEALLOCATE dbc;

SELECT
       DATEDIFF(DAY, (SELECT sqlserver_start_time FROM sys.dm_os_sys_info), GETDATE()) AS UptimeDays,
       DatabaseName, SchemaName, TableName, IndexName, IndexType, Fill_Factor, IndexSize_MB, User_Reads, User_Writes, Finding
INTO #Result
FROM #R
ORDER BY Finding, IndexSize_MB DESC;
SELECT * FROM #Result;
