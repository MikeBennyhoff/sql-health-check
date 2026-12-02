-- Own database loop instead of sp_MSforeachdb.
-- To keep the result small, each database keeps its 100 busiest and the result is cut to 100.
CREATE TABLE #IndexStats (
    DatabaseName SYSNAME, SchemaName SYSNAME, TableName SYSNAME, NumberOfIndexes INT, TotalReads BIGINT, TotalWrites BIGINT);

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000);
DECLARE dbc CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases WHERE database_id > 4 AND state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1 ORDER BY name;
OPEN dbc;
FETCH NEXT FROM dbc INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @t = N'INSERT INTO #IndexStats (DatabaseName, SchemaName, TableName, NumberOfIndexes, TotalReads, TotalWrites)
SELECT TOP (100) DB_NAME(), SCHEMA_NAME(t.schema_id), t.name, COUNT(idx.object_id),
       COALESCE(SUM(s.user_seeks + s.user_scans + s.user_lookups), 0),
       COALESCE(SUM(s.user_updates), 0)
FROM sys.tables AS t
JOIN sys.indexes AS idx ON t.object_id = idx.object_id
LEFT JOIN sys.dm_db_index_usage_stats AS s
       ON t.object_id = s.object_id AND idx.index_id = s.index_id AND s.database_id = DB_ID()
WHERE t.is_ms_shipped = 0
GROUP BY t.schema_id, t.name
ORDER BY COALESCE(SUM(s.user_seeks + s.user_scans + s.user_lookups), 0) DESC;';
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

SELECT TOP (100) @C AS ServerLabel, @DT AS CaptureDate, @DT_10 AS CaptureDate_10, @@SERVERNAME AS ServerName,
       DatabaseName, SchemaName, TableName, NumberOfIndexes, TotalReads, TotalWrites
FROM #IndexStats
ORDER BY TotalReads DESC;
