-- Security 6 of 15: permissions granted to the public role (every user of the database has them).
-- Read-only. Loops every online database the login can read; a database that cannot be read is skipped with a warning.
-- SUMMARY-ROWS: 20
CREATE TABLE #Result (DatabaseName sysname, ClassDesc nvarchar(60), PermissionName nvarchar(128), StateDesc nvarchar(60), SchemaName sysname NULL, ObjectName sysname NULL, ColumnName sysname NULL);

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000);
SET @t = N'INSERT INTO #Result (DatabaseName, ClassDesc, PermissionName, StateDesc, SchemaName, ObjectName, ColumnName)
SELECT DB_NAME(), p.class_desc, p.permission_name, p.state_desc,
       CASE p.class WHEN 1 THEN OBJECT_SCHEMA_NAME(p.major_id) WHEN 3 THEN SCHEMA_NAME(p.major_id) END,
       CASE WHEN p.class = 1 THEN OBJECT_NAME(p.major_id) END,
       CASE WHEN p.class = 1 AND p.minor_id > 0 THEN COL_NAME(p.major_id, p.minor_id) END
FROM sys.database_permissions AS p
WHERE p.grantee_principal_id = DATABASE_PRINCIPAL_ID(''public'') AND p.state IN (''G'', ''W'')
  AND NOT (p.class = 1 AND OBJECTPROPERTY(p.major_id, ''IsMSShipped'') = 1)
  AND NOT (p.class = 0 AND p.permission_name IN (''CONNECT'', ''VIEW ANY COLUMN ENCRYPTION KEY DEFINITION'', ''VIEW ANY COLUMN MASTER KEY DEFINITION''));';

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
