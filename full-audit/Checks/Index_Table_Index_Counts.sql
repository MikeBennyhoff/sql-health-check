-- Tables that may be over-indexed: the number of nonclustered indexes, their total size against the size of the table itself (heap or clustered index),
-- and the writes the table absorbs (every write maintains every index). Listed when a table has @MinIndexes (default 10) or more nonclustered indexes,
-- or when its nonclustered indexes take more than twice the space of its data (data of at least @MinMB, default 10 MB).
-- The count is a place to look, not a verdict: a reporting table with many read-only indexes can be right, a write-heavy table with many can be wrong.
-- Load-controlled, metadata only: the @MaxPerDb tables with the most nonclustered indexes per database (default 300); if a database has more, the check
-- finishes as PARTIAL and says so. Usage counters restart with the instance.
-- SUMMARY-ROWS: 20
DECLARE @MinIndexes int = 10, @MinMB decimal(18,2) = 10, @MaxPerDb int = 300;

CREATE TABLE #R (
    DatabaseName sysname, SchemaName sysname, TableName sysname, StorageType nvarchar(20), Table_Rows bigint, NonclusteredCount int,
    Data_MB decimal(18,2), Nonclustered_MB decimal(18,2), Nonclustered_To_Data_Ratio decimal(18,2) NULL, Table_Reads bigint, Table_Writes bigint);

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000), @n int;
DECLARE dbc CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases WHERE database_id > 4 AND state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1 ORDER BY name;
OPEN dbc;
FETCH NEXT FROM dbc INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @t = N'
SELECT TOP (@MaxPerDb) DB_NAME() AS d, sc.name AS s, o.name AS t,
       CASE WHEN MAX(CASE WHEN i.index_id = 1 THEN 1 ELSE 0 END) = 1 THEN N~Clustered~ ELSE N~Heap~ END AS st,
       MAX(CASE WHEN i.index_id < 2 THEN p.row_count ELSE 0 END) AS r,
       SUM(CASE WHEN i.index_id > 1 AND i.type = 2 THEN 1 ELSE 0 END) AS nc,
       CONVERT(decimal(18,2), SUM(CASE WHEN i.index_id < 2 THEN p.used_pages ELSE 0 END) * 8.0 / 1024.0) AS dmb,
       CONVERT(decimal(18,2), SUM(CASE WHEN i.index_id > 1 THEN p.used_pages ELSE 0 END) * 8.0 / 1024.0) AS nmb,
       CONVERT(decimal(18,2), NULL) AS ratio,
       SUM(CASE WHEN i.index_id < 2 THEN COALESCE(u.user_seeks + u.user_scans + u.user_lookups, 0) ELSE 0 END) AS rd,
       SUM(CASE WHEN i.index_id < 2 THEN COALESCE(u.user_updates, 0) ELSE 0 END) AS wr
INTO #X
FROM sys.objects AS o
JOIN sys.schemas AS sc ON sc.schema_id = o.schema_id
JOIN sys.indexes AS i ON i.object_id = o.object_id AND i.is_hypothetical = 0
JOIN (SELECT object_id, index_id, SUM(used_page_count) AS used_pages, SUM(row_count) AS row_count
      FROM sys.dm_db_partition_stats GROUP BY object_id, index_id) AS p ON p.object_id = i.object_id AND p.index_id = i.index_id
LEFT JOIN sys.dm_db_index_usage_stats AS u ON u.database_id = DB_ID() AND u.object_id = i.object_id AND u.index_id = i.index_id
WHERE o.type = ~U~ AND o.is_ms_shipped = 0
GROUP BY sc.name, o.name
HAVING SUM(CASE WHEN i.index_id > 1 AND i.type = 2 THEN 1 ELSE 0 END) >= @MinIndexes
    OR (SUM(CASE WHEN i.index_id < 2 THEN p.used_pages ELSE 0 END) * 8.0 / 1024.0 >= @MinMB
        AND SUM(CASE WHEN i.index_id > 1 THEN p.used_pages ELSE 0 END) > 2 * SUM(CASE WHEN i.index_id < 2 THEN p.used_pages ELSE 0 END))
ORDER BY SUM(CASE WHEN i.index_id > 1 AND i.type = 2 THEN 1 ELSE 0 END) DESC, SUM(CASE WHEN i.index_id > 1 THEN p.used_pages ELSE 0 END) DESC;
SELECT @n = @@ROWCOUNT;
UPDATE #X SET ratio = CASE WHEN dmb > 0 THEN CONVERT(decimal(18,2), nmb / dmb) END;
INSERT INTO #R SELECT * FROM #X;';
    SET @sql = N'USE ' + QUOTENAME(@db) + N'; ' + REPLACE(@t, N'~', N'''');
    BEGIN TRY
        SET @n = 0;
        EXEC sys.sp_executesql @sql, N'@MinIndexes int, @MinMB decimal(18,2), @MaxPerDb int, @n int OUTPUT', @MinIndexes = @MinIndexes, @MinMB = @MinMB, @MaxPerDb = @MaxPerDb, @n = @n OUTPUT;
        IF @n >= @MaxPerDb
        BEGIN
            SET @m = N'Database ' + @db + N' has at least ' + CONVERT(nvarchar(20), @MaxPerDb) + N' heavily indexed tables; only that many were listed.';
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
       DatabaseName, SchemaName, TableName, StorageType, Table_Rows, NonclusteredCount, Data_MB, Nonclustered_MB, Nonclustered_To_Data_Ratio, Table_Reads, Table_Writes
INTO #Result
FROM #R
ORDER BY NonclusteredCount DESC, Nonclustered_MB DESC;
SELECT * FROM #Result;
