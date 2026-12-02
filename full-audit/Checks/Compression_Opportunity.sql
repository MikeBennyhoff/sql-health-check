-- Large uncompressed tables and indexes (80 MB or more, rowstore, no data compression): candidates for page or row compression. The 200 largest per database. No estimate is run.
-- Read-only. Loops every online database the login can read; a database that cannot be read is skipped with a warning.
-- SUMMARY-ROWS: 20
CREATE TABLE #Result (DatabaseName sysname, SchemaName sysname, TableName sysname, IndexName sysname NULL, IndexType nvarchar(60), TableRows bigint, SizeMB bigint, Compression varchar(10));

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000);
SET @t = N'INSERT INTO #Result (DatabaseName, SchemaName, TableName, IndexName, IndexType, TableRows, SizeMB, Compression)
SELECT TOP (200) DB_NAME(), SCHEMA_NAME(o.schema_id), o.name, i.name, i.type_desc, SUM(p.rows), SUM(ps.pages) / 128, ''NONE''
FROM sys.partitions AS p
JOIN sys.indexes AS i ON i.object_id = p.object_id AND i.index_id = p.index_id
JOIN sys.objects AS o ON o.object_id = p.object_id AND o.type = ''U'' AND o.is_ms_shipped = 0
JOIN (SELECT object_id, index_id, partition_number, SUM(used_page_count) AS pages FROM sys.dm_db_partition_stats GROUP BY object_id, index_id, partition_number) AS ps
     ON ps.object_id = p.object_id AND ps.index_id = p.index_id AND ps.partition_number = p.partition_number
WHERE p.data_compression = 0 AND i.type IN (0, 1, 2) AND ps.pages >= 10000
GROUP BY o.schema_id, o.name, i.name, i.type_desc
ORDER BY SUM(ps.pages) DESC;';

DECLARE dbc CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases WHERE database_id > 4 AND state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1 ORDER BY name;
OPEN dbc;
FETCH NEXT FROM dbc INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @sql = N'USE ' + QUOTENAME(@db) + N'; ' + @t;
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

SELECT * FROM #Result;
