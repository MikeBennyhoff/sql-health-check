-- Inventory of the index types the overlap and unused-index reviews do not judge: full-text, XML, spatial, columnstore (clustered and nonclustered)
-- and memory-optimized (hash and range) indexes. They have their own rules (a columnstore index is not "unused" because it has no seeks; a full-text
-- index depends on a unique key index that must not be dropped), so they are listed here for a person to look at, never as drop candidates.
-- For a full-text index, KeyIndex is the unique index it depends on. Size is not reported for full-text indexes. Usage counters restart with the instance.
-- Read-only, metadata only; every database is listed in full.
-- SUMMARY-ROWS: 20
CREATE TABLE #R (
    DatabaseName sysname, Kind nvarchar(30), SchemaName sysname, TableName sysname, IndexName sysname NULL, KeyIndex sysname NULL,
    IndexSize_MB decimal(18,2) NULL, Total_Rows bigint NULL, User_Reads bigint NULL, User_Writes bigint NULL);

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000);
DECLARE dbc CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases WHERE database_id > 4 AND state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1 ORDER BY name;
OPEN dbc;
FETCH NEXT FROM dbc INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @t = N'
INSERT INTO #R
SELECT DB_NAME(), N~Full-text~, sc.name, o.name, NULL, ki.name, NULL, NULL, NULL, NULL
FROM sys.fulltext_indexes AS fi
JOIN sys.objects AS o ON o.object_id = fi.object_id AND o.is_ms_shipped = 0
JOIN sys.schemas AS sc ON sc.schema_id = o.schema_id
LEFT JOIN sys.indexes AS ki ON ki.object_id = fi.object_id AND ki.index_id = fi.unique_index_id;

INSERT INTO #R
SELECT DB_NAME(),
       CASE i.type WHEN 3 THEN N~XML~ WHEN 4 THEN N~Spatial~ WHEN 5 THEN N~Clustered columnstore~ WHEN 6 THEN N~Nonclustered columnstore~
                   WHEN 7 THEN N~Memory-optimized hash~ WHEN 8 THEN N~Memory-optimized range~ ELSE i.type_desc END,
       sc.name, o.name, i.name, NULL,
       CONVERT(decimal(18,2), (SELECT SUM(p.used_page_count) FROM sys.dm_db_partition_stats AS p WHERE p.object_id = i.object_id AND p.index_id = i.index_id) * 8.0 / 1024.0),
       (SELECT SUM(p.row_count) FROM sys.dm_db_partition_stats AS p WHERE p.object_id = i.object_id AND p.index_id = i.index_id),
       COALESCE(u.user_seeks + u.user_scans + u.user_lookups, 0), COALESCE(u.user_updates, 0)
FROM sys.indexes AS i
JOIN sys.objects AS o ON o.object_id = i.object_id AND o.type = ~U~ AND o.is_ms_shipped = 0
JOIN sys.schemas AS sc ON sc.schema_id = o.schema_id
LEFT JOIN sys.dm_db_index_usage_stats AS u ON u.database_id = DB_ID() AND u.object_id = i.object_id AND u.index_id = i.index_id
WHERE i.type IN (3, 4, 5, 6, 7, 8) AND i.is_hypothetical = 0;';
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
       DatabaseName, Kind, SchemaName, TableName, IndexName, KeyIndex, IndexSize_MB, Total_Rows, User_Reads, User_Writes
INTO #Result
FROM #R
ORDER BY Kind, IndexSize_MB DESC, DatabaseName, SchemaName, TableName;
SELECT * FROM #Result;
