-- DEEPSCAN
-- EST-SECONDS: 20
-- LOAD: Medium
-- Part of the -DeepScan group.
-- Health of columnstore indexes (clustered and nonclustered), which the rowstore checks do not judge. Per index, from the row-group physical stats
-- (SQL Server 2016 and later; an older server returns nothing):
--   * DeletedPct: share of the rows marked deleted but not yet removed; over about 10 percent the index reads dead data and wants a reorganize/rebuild;
--   * OpenGroups / ClosedGroups: rows still in the delta store (row format). A large delta store means loads are not reaching compressed form;
--   * AvgRowsPerCompressedGroup: the ideal is about 1,048,576. Far below it (many small groups) costs scan speed; TrimmedGroups says how many groups were
--     closed early (memory pressure, dictionary size, too few rows in a batch).
-- Read-only, metadata only. Databases with no columnstore index return nothing; every columnstore index is listed.
-- SUMMARY-ROWS: 20
CREATE TABLE #R (
    DatabaseName sysname, SchemaName sysname, TableName sysname, IndexName sysname, IndexType nvarchar(60), RowGroups int, CompressedGroups int, OpenGroups int, ClosedGroups int,
    Total_Rows bigint, Deleted_Rows bigint, DeletedPct decimal(18,2) NULL, AvgRowsPerCompressedGroup bigint NULL, TrimmedGroups int, Size_MB decimal(18,2));

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000);
DECLARE dbc CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases WHERE database_id > 4 AND state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1 ORDER BY name;
OPEN dbc;
FETCH NEXT FROM dbc INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @t = N'
IF OBJECT_ID(N~sys.dm_db_column_store_row_group_physical_stats~) IS NOT NULL AND EXISTS (SELECT 1 FROM sys.indexes WHERE type IN (5, 6))
BEGIN
    INSERT INTO #R
    SELECT DB_NAME(), sc.name, o.name, i.name, i.type_desc, COUNT(*),
           SUM(CASE WHEN rg.state_desc = N~COMPRESSED~ THEN 1 ELSE 0 END), SUM(CASE WHEN rg.state_desc = N~OPEN~ THEN 1 ELSE 0 END), SUM(CASE WHEN rg.state_desc = N~CLOSED~ THEN 1 ELSE 0 END),
           SUM(rg.total_rows), SUM(rg.deleted_rows), CONVERT(decimal(18,2), 100.0 * SUM(rg.deleted_rows) / NULLIF(SUM(rg.total_rows), 0)),
           SUM(CASE WHEN rg.state_desc = N~COMPRESSED~ THEN rg.total_rows ELSE 0 END) / NULLIF(SUM(CASE WHEN rg.state_desc = N~COMPRESSED~ THEN 1 ELSE 0 END), 0),
           SUM(CASE WHEN rg.trim_reason_desc IS NOT NULL AND rg.trim_reason_desc NOT IN (N~NO_TRIM~, N~UNKNOWN_UPGRADED_FROM_PREVIOUS_VERSION~) THEN 1 ELSE 0 END),
           CONVERT(decimal(18,2), SUM(rg.size_in_bytes) / 1048576.0)
    FROM sys.dm_db_column_store_row_group_physical_stats AS rg
    JOIN sys.indexes AS i ON i.object_id = rg.object_id AND i.index_id = rg.index_id
    JOIN sys.objects AS o ON o.object_id = i.object_id AND o.is_ms_shipped = 0
    JOIN sys.schemas AS sc ON sc.schema_id = o.schema_id
    GROUP BY sc.name, o.name, i.name, i.type_desc;
END';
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
       DatabaseName, SchemaName, TableName, IndexName, IndexType, RowGroups, CompressedGroups, OpenGroups, ClosedGroups, Total_Rows, Deleted_Rows, DeletedPct,
       AvgRowsPerCompressedGroup, TrimmedGroups, Size_MB
INTO #Result
FROM #R
ORDER BY DeletedPct DESC, Size_MB DESC;
SELECT * FROM #Result;
