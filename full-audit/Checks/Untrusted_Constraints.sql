-- Foreign keys and check constraints that are disabled or not trusted (the optimizer ignores them and old rows may break them).
-- Read-only. Loops every online database the login can read; a database that cannot be read is skipped with a warning.
-- SUMMARY-ROWS: 20
CREATE TABLE #Result (DatabaseName sysname, ConstraintType varchar(20), TableName nvarchar(300), ConstraintName sysname, IsDisabled bit, IsNotTrusted bit);

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000);
SET @t = N'INSERT INTO #Result (DatabaseName, ConstraintType, TableName, ConstraintName, IsDisabled, IsNotTrusted)
SELECT DB_NAME(), ''Foreign key'', OBJECT_SCHEMA_NAME(f.parent_object_id) + ''.'' + OBJECT_NAME(f.parent_object_id), f.name, f.is_disabled, f.is_not_trusted
FROM sys.foreign_keys AS f WHERE f.is_disabled = 1 OR f.is_not_trusted = 1
UNION ALL
SELECT DB_NAME(), ''Check constraint'', OBJECT_SCHEMA_NAME(c.parent_object_id) + ''.'' + OBJECT_NAME(c.parent_object_id), c.name, c.is_disabled, c.is_not_trusted
FROM sys.check_constraints AS c WHERE (c.is_disabled = 1 OR c.is_not_trusted = 1) AND c.is_ms_shipped = 0;';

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
