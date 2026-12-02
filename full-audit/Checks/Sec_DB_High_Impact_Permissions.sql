-- Security 9 of 15: who holds high-impact permissions (CONTROL, TAKE OWNERSHIP, IMPERSONATE, ALTER, ALTER ANY ...).
-- Read-only. Loops every online database the login can read; a database that cannot be read is skipped with a warning.
-- SUMMARY-ROWS: 20
CREATE TABLE #Result (DatabaseName sysname, GranteeName sysname, GranteeType nvarchar(60), ClassDesc nvarchar(60), PermissionName nvarchar(128), StateDesc nvarchar(60), Securable nvarchar(400), Impact varchar(10));

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000);
SET @t = N'INSERT INTO #Result (DatabaseName, GranteeName, GranteeType, ClassDesc, PermissionName, StateDesc, Securable, Impact)
SELECT DB_NAME(), gp.name, gp.type_desc, p.class_desc, p.permission_name, p.state_desc,
       CASE p.class WHEN 0 THEN DB_NAME() WHEN 1 THEN OBJECT_SCHEMA_NAME(p.major_id) + ''.'' + OBJECT_NAME(p.major_id)
                    WHEN 3 THEN SCHEMA_NAME(p.major_id) WHEN 4 THEN USER_NAME(p.major_id) ELSE CONVERT(varchar(20), p.major_id) END,
       CASE WHEN p.permission_name IN (''CONTROL'', ''TAKE OWNERSHIP'', ''IMPERSONATE'') OR p.permission_name LIKE ''ALTER ANY%'' THEN ''High'' ELSE ''Medium'' END
FROM sys.database_permissions AS p
JOIN sys.database_principals AS gp ON gp.principal_id = p.grantee_principal_id
WHERE p.state IN (''G'', ''W'') AND gp.name NOT IN (''dbo'', ''sys'', ''public'') AND ISNULL(gp.is_fixed_role, 0) = 0
  AND (p.permission_name IN (''CONTROL'', ''TAKE OWNERSHIP'', ''IMPERSONATE'', ''ALTER'') OR p.permission_name LIKE ''ALTER ANY%'')
  AND NOT (p.class = 1 AND OBJECTPROPERTY(p.major_id, ''IsMSShipped'') = 1);';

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
