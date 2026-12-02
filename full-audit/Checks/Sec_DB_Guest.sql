-- Security 2 of 15: the guest user. Any permission granted to guest (CONNECT included) is reachable by every login.
-- Read-only. Loops every online database the login can read; a database that cannot be read is skipped with a warning.
-- SUMMARY-ROWS: 20
CREATE TABLE #Result (DatabaseName sysname, ClassDesc nvarchar(60), PermissionName nvarchar(128), StateDesc nvarchar(60), SecurableName nvarchar(400), IsSystemDb bit);

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000);
SET @t = N'INSERT INTO #Result (DatabaseName, ClassDesc, PermissionName, StateDesc, SecurableName, IsSystemDb)
SELECT DB_NAME(), p.class_desc, p.permission_name, p.state_desc,
       CASE p.class WHEN 1 THEN OBJECT_SCHEMA_NAME(p.major_id) + ''.'' + OBJECT_NAME(p.major_id) WHEN 3 THEN SCHEMA_NAME(p.major_id) ELSE NULL END,
       CASE WHEN DB_ID() <= 4 THEN 1 ELSE 0 END
FROM sys.database_permissions AS p
WHERE p.grantee_principal_id = DATABASE_PRINCIPAL_ID(''guest'') AND p.state IN (''G'', ''W'')
  AND NOT (p.class = 1 AND OBJECTPROPERTY(p.major_id, ''IsMSShipped'') = 1);';

DECLARE dbc CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases WHERE 1 = 1 AND state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1 ORDER BY name;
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
