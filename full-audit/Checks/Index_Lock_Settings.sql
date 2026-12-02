-- Indexes with ALLOW_ROW_LOCKS or ALLOW_PAGE_LOCKS turned off. Row locks off forces page or table locks, page locks off forces row or table locks:
-- both are a quiet cause of blocking and of lock escalation, and nothing in a plan or a job history shows that the setting is the reason.
-- Read-only, metadata only; every database is listed in full (this setting is rarely changed). Usage counters restart with the instance.
-- SUMMARY-ROWS: 20
CREATE TABLE #R (
    DatabaseName sysname, SchemaName sysname, TableName sysname, IndexName sysname, IndexType nvarchar(60),
    AllowRowLocks bit, AllowPageLocks bit, IndexSize_MB decimal(18,2) NULL, User_Reads bigint, User_Writes bigint);

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000);
DECLARE dbc CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases WHERE database_id > 4 AND state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1 ORDER BY name;
OPEN dbc;
FETCH NEXT FROM dbc INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @t = N'
INSERT INTO #R
SELECT DB_NAME(), sc.name, o.name, i.name, i.type_desc, i.allow_row_locks, i.allow_page_locks,
       CONVERT(decimal(18,2), (SELECT SUM(p.used_page_count) FROM sys.dm_db_partition_stats AS p WHERE p.object_id = i.object_id AND p.index_id = i.index_id) * 8.0 / 1024.0),
       COALESCE(u.user_seeks + u.user_scans + u.user_lookups, 0), COALESCE(u.user_updates, 0)
FROM sys.indexes AS i
JOIN sys.objects AS o ON o.object_id = i.object_id AND o.type = ~U~ AND o.is_ms_shipped = 0
JOIN sys.schemas AS sc ON sc.schema_id = o.schema_id
LEFT JOIN sys.dm_db_index_usage_stats AS u ON u.database_id = DB_ID() AND u.object_id = i.object_id AND u.index_id = i.index_id
WHERE i.index_id > 0 AND i.is_hypothetical = 0 AND i.name IS NOT NULL AND (i.allow_row_locks = 0 OR i.allow_page_locks = 0);';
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
       DatabaseName, SchemaName, TableName, IndexName, IndexType, AllowRowLocks, AllowPageLocks, IndexSize_MB, User_Reads, User_Writes
INTO #Result
FROM #R
ORDER BY User_Writes DESC, DatabaseName, SchemaName, TableName, IndexName;
SELECT * FROM #Result;
