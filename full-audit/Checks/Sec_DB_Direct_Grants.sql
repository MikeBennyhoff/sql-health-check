-- Security 8 of 15: object and column permissions granted straight to users instead of through roles.
-- Read-only. Loops every online database the login can read; a database that cannot be read is skipped with a warning.
-- SUMMARY-ROWS: 20
CREATE TABLE #Result (DatabaseName sysname, GranteeName sysname, GranteeType nvarchar(60), GrantCount int, ObjectCount int, PermissionList nvarchar(400));

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000);
SET @t = N'INSERT INTO #Result (DatabaseName, GranteeName, GranteeType, GrantCount, ObjectCount, PermissionList)
SELECT DB_NAME(), gp.name, gp.type_desc, COUNT(*), COUNT(DISTINCT p.major_id),
       STUFF((SELECT DISTINCT '', '' + p2.permission_name FROM sys.database_permissions AS p2
              WHERE p2.grantee_principal_id = gp.principal_id AND p2.class = 1 AND p2.state IN (''G'', ''W'') FOR XML PATH('''')), 1, 2, '''')
FROM sys.database_permissions AS p
JOIN sys.database_principals AS gp ON gp.principal_id = p.grantee_principal_id
WHERE p.class = 1 AND p.state IN (''G'', ''W'') AND gp.type IN (''S'', ''U'', ''G'') AND gp.name <> ''dbo'' AND OBJECTPROPERTY(p.major_id, ''IsMSShipped'') = 0
GROUP BY gp.principal_id, gp.name, gp.type_desc;';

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
