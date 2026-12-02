-- Load-controlled. Fragmentation is measured in LIMITED mode (upper index pages only, never a table scan), and only for:
--   * indexes of at least @MinPages pages (default 10,000 = about 80 MB; fragmentation of a small index means nothing), never heaps;
--   * the largest indexes first, until @BudgetSeconds have passed (default 30). If the budget runs out the check finishes as PARTIAL
--     and says how many indexes were examined, so the result is never mistaken for a full scan.
-- To change the limits, edit the two numbers below. Set @BudgetSeconds to 0 to examine every candidate (slow on large servers).
-- Own database loop instead of sp_MSforeachdb; results go to a local #temp table.
DECLARE @MinPages bigint = 10000, @BudgetSeconds int = 30;

CREATE TABLE #Tbl (
    ServerName VARCHAR(128), DBName VARCHAR(128), SchemaName VARCHAR(500), TableName VARCHAR(500), IndexName VARCHAR(500),
    FragPercent FLOAT, ForwardedRecordCount INT, IndexType TINYINT, IsPrimaryKey BIT);
CREATE TABLE #Cand (DatabaseName sysname, SchemaName sysname, TableName sysname, IndexName sysname, ObjectId int, IndexId int,
    IndexType tinyint, IsPrimaryKey bit, Pages bigint);

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000);
DECLARE @sn sysname, @tn sysname, @in sysname, @oid int, @iid int, @it tinyint, @pk bit;
DECLARE @start datetime2 = SYSDATETIME(), @done int = 0, @total int;

-- 1. cheap pass: which indexes are big enough to matter (metadata only, no page reads)
DECLARE dbc CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases WHERE database_id > 4 AND state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1 ORDER BY name;
OPEN dbc;
FETCH NEXT FROM dbc INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @t = N'INSERT INTO #Cand (DatabaseName, SchemaName, TableName, IndexName, ObjectId, IndexId, IndexType, IsPrimaryKey, Pages)
SELECT DB_NAME(), sc.name, o.name, i.name, i.object_id, i.index_id, i.type, i.is_primary_key, p.pages
FROM sys.indexes AS i
JOIN sys.objects AS o ON o.object_id = i.object_id AND o.type = ~U~
JOIN sys.schemas AS sc ON sc.schema_id = o.schema_id
JOIN (SELECT object_id, index_id, SUM(used_page_count) AS pages FROM sys.dm_db_partition_stats GROUP BY object_id, index_id HAVING SUM(used_page_count) >= @MinPages) AS p
     ON p.object_id = i.object_id AND p.index_id = i.index_id
WHERE i.index_id > 0 AND i.name IS NOT NULL;';
    SET @sql = N'USE ' + QUOTENAME(@db) + N'; ' + REPLACE(@t, N'~', N'''');
    BEGIN TRY
        EXEC sys.sp_executesql @sql, N'@MinPages bigint', @MinPages = @MinPages;
    END TRY
    BEGIN CATCH
        SET @m = N'Database ' + @db + N' skipped: ' + ERROR_MESSAGE();
        RAISERROR(N'%s', 10, 1, @m) WITH NOWAIT;
    END CATCH
    FETCH NEXT FROM dbc INTO @db;
END
CLOSE dbc;
DEALLOCATE dbc;

SELECT @total = COUNT(*) FROM #Cand;

-- 2. measure the largest first, inside the time budget
DECLARE ic CURSOR LOCAL FAST_FORWARD FOR
    SELECT DatabaseName, SchemaName, TableName, IndexName, ObjectId, IndexId, IndexType, IsPrimaryKey FROM #Cand ORDER BY Pages DESC;
OPEN ic;
FETCH NEXT FROM ic INTO @db, @sn, @tn, @in, @oid, @iid, @it, @pk;
WHILE @@FETCH_STATUS = 0
BEGIN
    IF @BudgetSeconds > 0 AND DATEDIFF(SECOND, @start, SYSDATETIME()) >= @BudgetSeconds
    BEGIN
        SET @m = N'Index fragmentation examined ' + CONVERT(nvarchar(20), @done) + N' of ' + CONVERT(nvarchar(20), @total)
               + N' indexes of ' + CONVERT(nvarchar(20), @MinPages) + N' pages or more (largest first) before the ' + CONVERT(nvarchar(10), @BudgetSeconds)
               + N'-second budget ran out. The remaining, smaller indexes were not checked.';
        RAISERROR(N'%s', 10, 1, @m) WITH NOWAIT;
        BREAK;
    END
    SET @sql = N'USE ' + QUOTENAME(@db) + N'; INSERT INTO #Tbl
SELECT @@SERVERNAME, DB_NAME(), @sn, @tn, @in, s.avg_fragmentation_in_percent, s.forwarded_record_count, @it, @pk
FROM sys.dm_db_index_physical_stats(DB_ID(), @oid, @iid, NULL, ''LIMITED'') AS s
WHERE s.index_level = 0 AND s.avg_fragmentation_in_percent > 20;';
    BEGIN TRY
        EXEC sys.sp_executesql @sql, N'@sn sysname, @tn sysname, @in sysname, @oid int, @iid int, @it tinyint, @pk bit',
             @sn = @sn, @tn = @tn, @in = @in, @oid = @oid, @iid = @iid, @it = @it, @pk = @pk;
    END TRY
    BEGIN CATCH
        SET @m = N'Index ' + @db + N'.' + @tn + N'.' + @in + N' skipped: ' + ERROR_MESSAGE();
        RAISERROR(N'%s', 10, 1, @m) WITH NOWAIT;
    END CATCH
    SET @done += 1;
    FETCH NEXT FROM ic INTO @db, @sn, @tn, @in, @oid, @iid, @it, @pk;
END
CLOSE ic;
DEALLOCATE ic;

SELECT @C AS ServerLabel, @@SERVERNAME AS ServerName, GETDATE() AS CaptureDate,
       DBName, SchemaName, TableName, IndexName, FragPercent, ForwardedRecordCount, IndexType, IsPrimaryKey
FROM #Tbl
ORDER BY FragPercent DESC;
