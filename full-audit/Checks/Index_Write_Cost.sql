-- DEEPSCAN
-- EST-SECONDS: 30
-- LOAD: Medium
-- Part of the -DeepScan group.
-- What each index costs to keep, in ROWS maintained rather than statements: leaf-level inserts, updates and deletes per index from
-- sys.dm_db_index_operational_stats (usage_stats counts one per statement, so a bulk load of a million rows looks like "1 write"). Set beside the
-- reads the index earned (Reads, from usage stats) this gives Modifications_Per_Read: a high figure on a nonclustered index is an index that is
-- mostly cost, and the number to look at before ADDING an index to a heavily written table (the proposed index will cost about the same per row).
-- Counters restart with the instance (UptimeDays on every row) and are totals, not a rate.
-- Load-controlled, metadata only (in-memory counters, no index pages): indexes with at least one modification; the @MaxPerDb with the most
-- modifications per database (default 300); if a database has more, the check finishes as PARTIAL and says so.
-- SUMMARY-ROWS: 20
DECLARE @MaxPerDb int = 300;

CREATE TABLE #R (
    DatabaseName sysname, SchemaName sysname, TableName sysname, IndexName sysname, IndexType nvarchar(60), IndexSize_MB decimal(18,2) NULL,
    Leaf_Inserts bigint, Leaf_Updates bigint, Leaf_Deletes bigint, Leaf_Modifications bigint, Reads bigint);

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000), @n int;
DECLARE dbc CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases WHERE database_id > 4 AND state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1 ORDER BY name;
OPEN dbc;
FETCH NEXT FROM dbc INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @t = N'
SELECT TOP (@MaxPerDb) DB_NAME() AS d, sc.name AS s, o.name AS t, COALESCE(i.name, N~(heap)~) AS ix, i.type_desc AS ty,
       CONVERT(decimal(18,2), (SELECT SUM(p.used_page_count) FROM sys.dm_db_partition_stats AS p WHERE p.object_id = i.object_id AND p.index_id = i.index_id) * 8.0 / 1024.0) AS mb,
       SUM(os.leaf_insert_count) AS ins, SUM(os.leaf_update_count) AS upd, SUM(os.leaf_delete_count) AS del,
       SUM(os.leaf_insert_count + os.leaf_update_count + os.leaf_delete_count) AS tot,
       COALESCE(MAX(u.user_seeks + u.user_scans + u.user_lookups), 0) AS rd
INTO #X
FROM sys.dm_db_index_operational_stats(DB_ID(), NULL, NULL, NULL) AS os
JOIN sys.indexes AS i ON i.object_id = os.object_id AND i.index_id = os.index_id
JOIN sys.objects AS o ON o.object_id = i.object_id AND o.type = ~U~ AND o.is_ms_shipped = 0
JOIN sys.schemas AS sc ON sc.schema_id = o.schema_id
LEFT JOIN sys.dm_db_index_usage_stats AS u ON u.database_id = DB_ID() AND u.object_id = i.object_id AND u.index_id = i.index_id
GROUP BY sc.name, o.name, i.name, i.type_desc, i.object_id, i.index_id
HAVING SUM(os.leaf_insert_count + os.leaf_update_count + os.leaf_delete_count) > 0
ORDER BY SUM(os.leaf_insert_count + os.leaf_update_count + os.leaf_delete_count) DESC;
SELECT @n = @@ROWCOUNT;
INSERT INTO #R SELECT * FROM #X;';
    SET @sql = N'USE ' + QUOTENAME(@db) + N'; ' + REPLACE(@t, N'~', N'''');
    BEGIN TRY
        SET @n = 0;
        EXEC sys.sp_executesql @sql, N'@MaxPerDb int, @n int OUTPUT', @MaxPerDb = @MaxPerDb, @n = @n OUTPUT;
        IF @n >= @MaxPerDb
        BEGIN
            SET @m = N'Database ' + @db + N' has at least ' + CONVERT(nvarchar(20), @MaxPerDb) + N' modified indexes; only the ' + CONVERT(nvarchar(20), @MaxPerDb) + N' with the most modifications were listed.';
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
       DatabaseName, SchemaName, TableName, IndexName, IndexType, IndexSize_MB, Leaf_Inserts, Leaf_Updates, Leaf_Deletes, Leaf_Modifications, Reads,
       CONVERT(decimal(18,1), 1.0 * Leaf_Modifications / NULLIF(Reads, 0)) AS Modifications_Per_Read
INTO #Result
FROM #R
ORDER BY Leaf_Modifications DESC;
SELECT * FROM #Result;
