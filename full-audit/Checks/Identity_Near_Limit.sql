-- Identity columns that have used 50% or more of their data type (an int identity stops at 2,147,483,647).
-- Read-only. Loops every online database the login can read; a database that cannot be read is skipped with a warning.
-- SUMMARY-ROWS: 20
CREATE TABLE #Result (DatabaseName sysname, SchemaName sysname, TableName sysname, ColumnName sysname, DataType sysname, LastValue bigint, MaxValue bigint, PercentUsed decimal(5,1));

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000);
SET @t = N'INSERT INTO #Result (DatabaseName, SchemaName, TableName, ColumnName, DataType, LastValue, MaxValue, PercentUsed)
SELECT DB_NAME(), SCHEMA_NAME(o.schema_id), o.name, ic.name, t.name, CONVERT(bigint, ic.last_value), m.mx,
       CONVERT(decimal(5, 1), CONVERT(bigint, ic.last_value) * 100.0 / m.mx)
FROM sys.identity_columns AS ic
JOIN sys.objects AS o ON o.object_id = ic.object_id AND o.type = ''U''
JOIN sys.types AS t ON t.user_type_id = ic.user_type_id
CROSS APPLY (SELECT CASE t.name WHEN ''tinyint'' THEN CONVERT(bigint, 255) WHEN ''smallint'' THEN CONVERT(bigint, 32767) WHEN ''int'' THEN CONVERT(bigint, 2147483647)
                                WHEN ''bigint'' THEN CONVERT(bigint, 9223372036854775807) END AS mx) AS m
WHERE ic.last_value IS NOT NULL AND m.mx IS NOT NULL AND CONVERT(bigint, ic.last_value) * 100.0 / m.mx >= 50;';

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
