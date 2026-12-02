-- Security 10 of 15: database-wide or schema-wide SELECT and EXECUTE grants.
-- Read-only. Loops every online database the login can read; a database that cannot be read is skipped with a warning.
-- SUMMARY-ROWS: 20
CREATE TABLE #Result (DatabaseName sysname, GranteeName sysname, GranteeType nvarchar(60), ClassDesc nvarchar(60), PermissionName nvarchar(128), StateDesc nvarchar(60), Securable nvarchar(400));

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000);
SET @t = N'INSERT INTO #Result (DatabaseName, GranteeName, GranteeType, ClassDesc, PermissionName, StateDesc, Securable)
SELECT DB_NAME(), gp.name, gp.type_desc, p.class_desc, p.permission_name, p.state_desc,
       CASE p.class WHEN 0 THEN DB_NAME() ELSE SCHEMA_NAME(p.major_id) END
FROM sys.database_permissions AS p
JOIN sys.database_principals AS gp ON gp.principal_id = p.grantee_principal_id
WHERE p.class IN (0, 3) AND p.permission_name IN (''SELECT'', ''EXECUTE'') AND p.state IN (''G'', ''W'')
  AND gp.name NOT IN (''dbo'', ''sys'') AND ISNULL(gp.is_fixed_role, 0) = 0;';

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
