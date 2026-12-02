-- Disabled indexes left behind. A disabled index takes no space but is still defined: a maintenance job or a person can rebuild it back into use,
-- it hides what the design intended, and a disabled CLUSTERED index makes the whole table unreadable (IsClustered = 1 is urgent).
-- Read-only, metadata only; every database is listed in full (disabled indexes are rare).
-- SUMMARY-ROWS: 20
CREATE TABLE #R (
    DatabaseName sysname, SchemaName sysname, TableName sysname, IndexName sysname NULL, IndexType nvarchar(60),
    IsClustered bit, IsUnique bit, IsPrimaryKey bit, IsUniqueConstraint bit, ObjectKind nvarchar(10), Table_Rows bigint NULL);

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000);
DECLARE dbc CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases WHERE database_id > 4 AND state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1 ORDER BY name;
OPEN dbc;
FETCH NEXT FROM dbc INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @t = N'
INSERT INTO #R
SELECT DB_NAME(), sc.name, o.name, i.name, i.type_desc, CASE WHEN i.type = 1 THEN 1 ELSE 0 END, i.is_unique, i.is_primary_key, i.is_unique_constraint,
       CASE o.type WHEN ~U~ THEN ~Table~ WHEN ~V~ THEN ~View~ ELSE o.type END,
       (SELECT SUM(p.row_count) FROM sys.dm_db_partition_stats AS p WHERE p.object_id = o.object_id AND p.index_id < 2)
FROM sys.indexes AS i
JOIN sys.objects AS o ON o.object_id = i.object_id AND o.type IN (~U~, ~V~) AND o.is_ms_shipped = 0
JOIN sys.schemas AS sc ON sc.schema_id = o.schema_id
WHERE i.is_disabled = 1 AND i.index_id > 0;';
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
       DatabaseName, SchemaName, TableName, IndexName, IndexType, IsClustered, IsUnique, IsPrimaryKey, IsUniqueConstraint, ObjectKind, Table_Rows
INTO #Result
FROM #R
ORDER BY IsClustered DESC, DatabaseName, SchemaName, TableName, IndexName;
SELECT * FROM #Result;
