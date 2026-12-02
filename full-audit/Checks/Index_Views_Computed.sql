-- Two kinds of index that are easy to miss in a review and expensive to keep:
--   * "Indexed view": a view with a clustered index. Its data is stored and re-maintained on every write to every table underneath it, and it
--     can block or be blocked by those writes; dropping a base-table index it depends on, or the view's own index, changes what the view costs.
--   * "Index on computed column": an index whose key or include column is a computed column. A non-persisted computed column is evaluated for
--     every write (Persisted = 0 shows which); the definition (first 200 characters) is included so the cost can be judged.
-- Read-only, metadata only; every database is listed in full. Usage counters restart with the instance.
-- SUMMARY-ROWS: 20
CREATE TABLE #R (
    DatabaseName sysname, Kind nvarchar(30), SchemaName sysname, ObjectName sysname, IndexName sysname NULL, ColumnName sysname NULL,
    Persisted bit NULL, Definition nvarchar(200) NULL, IndexSize_MB decimal(18,2) NULL, Total_Rows bigint NULL, User_Reads bigint, User_Writes bigint);

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000);
DECLARE dbc CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases WHERE database_id > 4 AND state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1 ORDER BY name;
OPEN dbc;
FETCH NEXT FROM dbc INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @t = N'
INSERT INTO #R
SELECT DB_NAME(), N~Indexed view~, sc.name, v.name, i.name, NULL, NULL, NULL,
       CONVERT(decimal(18,2), p.used_pages * 8.0 / 1024.0), p.row_count,
       COALESCE(u.user_seeks + u.user_scans + u.user_lookups, 0), COALESCE(u.user_updates, 0)
FROM sys.views AS v
JOIN sys.schemas AS sc ON sc.schema_id = v.schema_id
JOIN sys.indexes AS i ON i.object_id = v.object_id AND i.index_id = 1 AND i.is_hypothetical = 0
CROSS APPLY (SELECT SUM(x.used_page_count) AS used_pages, SUM(x.row_count) AS row_count FROM sys.dm_db_partition_stats AS x
             WHERE x.object_id = i.object_id AND x.index_id = i.index_id) AS p
LEFT JOIN sys.dm_db_index_usage_stats AS u ON u.database_id = DB_ID() AND u.object_id = i.object_id AND u.index_id = i.index_id
WHERE v.is_ms_shipped = 0;

INSERT INTO #R
SELECT DB_NAME(), N~Index on computed column~, sc.name, o.name, i.name, c.name, cc.is_persisted, LEFT(cc.definition, 200),
       CONVERT(decimal(18,2), p.used_pages * 8.0 / 1024.0), p.row_count,
       COALESCE(u.user_seeks + u.user_scans + u.user_lookups, 0), COALESCE(u.user_updates, 0)
FROM sys.index_columns AS ic
JOIN sys.computed_columns AS cc ON cc.object_id = ic.object_id AND cc.column_id = ic.column_id
JOIN sys.columns AS c ON c.object_id = ic.object_id AND c.column_id = ic.column_id
JOIN sys.indexes AS i ON i.object_id = ic.object_id AND i.index_id = ic.index_id AND i.is_hypothetical = 0
JOIN sys.objects AS o ON o.object_id = i.object_id AND o.type = ~U~ AND o.is_ms_shipped = 0
JOIN sys.schemas AS sc ON sc.schema_id = o.schema_id
CROSS APPLY (SELECT SUM(x.used_page_count) AS used_pages, SUM(x.row_count) AS row_count FROM sys.dm_db_partition_stats AS x
             WHERE x.object_id = i.object_id AND x.index_id = i.index_id) AS p
LEFT JOIN sys.dm_db_index_usage_stats AS u ON u.database_id = DB_ID() AND u.object_id = i.object_id AND u.index_id = i.index_id;';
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
       DATEDIFF(DAY, (SELECT sqlserver_start_time FROM sys.dm_os_sys_info), GETDATE()) AS UptimeDays,
       DatabaseName, Kind, SchemaName, ObjectName, IndexName, ColumnName, Persisted, Definition, IndexSize_MB, Total_Rows, User_Reads, User_Writes
INTO #Result
FROM #R
ORDER BY Kind, User_Writes DESC, DatabaseName, SchemaName, ObjectName, IndexName;
SELECT * FROM #Result;
