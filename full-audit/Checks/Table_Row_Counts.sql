-- Returns row counts for every table in every online user database.
CREATE TABLE #R (DatabaseName sysname, SchemaName sysname, TableName sysname, zRowCount bigint);

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000);
DECLARE dbc CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases WHERE database_id > 4 AND state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1 ORDER BY name;
OPEN dbc;
FETCH NEXT FROM dbc INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @t = N'INSERT INTO #R (DatabaseName, SchemaName, TableName, zRowCount)
SELECT DB_NAME(), s.name, t.name, SUM(p.rows)
FROM sys.tables t
INNER JOIN sys.schemas s ON t.schema_id = s.schema_id
INNER JOIN sys.partitions p ON t.object_id = p.object_id
WHERE p.index_id IN (0, 1)
GROUP BY t.object_id, s.name, t.name;';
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

SELECT @C AS ServerLabel, @@SERVERNAME AS ServerName, CAST(GETDATE() AS DATE) AS DateRecorded,
       DatabaseName, SchemaName, TableName, zRowCount
FROM #R
ORDER BY zRowCount DESC;
