-- DEEPSCAN
-- EST-SECONDS: 20
-- LOAD: Medium
-- Part of the -DeepScan group.
-- Partitioned indexes and tables, one row per index: the partition scheme and function, how many partitions, how many are EMPTY, how skewed the data is
-- (LargestPartition_Pct = the biggest partition's share of the rows; near 100 means partitioning is not spreading the data), and whether the index
-- is ALIGNED with its table (IsAligned = 0: the index is partitioned differently from the table, so switching or dropping a partition has to rebuild
-- it, and a non-aligned unique index cannot be used for partition switching). Rare in most servers and costly when it is wrong.
-- Read-only, metadata only; every partitioned index is listed. A database with no partitioned tables returns nothing.
-- SUMMARY-ROWS: 20
CREATE TABLE #R (
    DatabaseName sysname, SchemaName sysname, TableName sysname, IndexName sysname NULL, IndexType nvarchar(60), PartitionScheme sysname, PartitionFunction sysname,
    PartitionCount int, EmptyPartitions int, Total_Rows bigint, LargestPartition_Pct decimal(18,2) NULL, IsAligned bit, Size_MB decimal(18,2));

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000);
DECLARE dbc CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases WHERE database_id > 4 AND state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1 ORDER BY name;
OPEN dbc;
FETCH NEXT FROM dbc INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @t = N'
INSERT INTO #R
SELECT DB_NAME(), sc.name, o.name, i.name, i.type_desc, ps.name, pf.name, pp.pc, pp.empty, pp.totr,
       CONVERT(decimal(18,2), 100.0 * pp.maxr / NULLIF(pp.totr, 0)),
       CASE WHEN i.data_space_id = (SELECT TOP (1) b.data_space_id FROM sys.indexes AS b WHERE b.object_id = i.object_id AND b.index_id IN (0, 1) ORDER BY b.index_id DESC) THEN 1 ELSE 0 END,
       CONVERT(decimal(18,2), pp.up * 8.0 / 1024.0)
FROM sys.indexes AS i
JOIN sys.objects AS o ON o.object_id = i.object_id AND o.type = ~U~ AND o.is_ms_shipped = 0
JOIN sys.schemas AS sc ON sc.schema_id = o.schema_id
JOIN sys.partition_schemes AS ps ON ps.data_space_id = i.data_space_id
JOIN sys.partition_functions AS pf ON pf.function_id = ps.function_id
CROSS APPLY (SELECT COUNT(*) AS pc, SUM(CASE WHEN x.row_count = 0 THEN 1 ELSE 0 END) AS empty, MAX(x.row_count) AS maxr, SUM(x.row_count) AS totr, SUM(x.used_page_count) AS up
             FROM sys.dm_db_partition_stats AS x WHERE x.object_id = i.object_id AND x.index_id = i.index_id) AS pp
WHERE i.is_hypothetical = 0;';
    SET @sql = N'USE ' + QUOTENAME(@db) + N'; ' + REPLACE(@t, N'~', N'''');
    BEGIN TRY
        EXEC sys.sp_executesql @sql;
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
       DatabaseName, SchemaName, TableName, IndexName, IndexType, PartitionScheme, PartitionFunction, PartitionCount, EmptyPartitions, Total_Rows, LargestPartition_Pct, IsAligned, Size_MB
INTO #Result
FROM #R
ORDER BY IsAligned, Size_MB DESC;
SELECT * FROM #Result;
