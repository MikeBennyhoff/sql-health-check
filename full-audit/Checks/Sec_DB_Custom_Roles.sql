-- Security 12 of 15: user-defined database roles, their members, and any fixed roles they belong to.
-- Read-only. Loops every online database the login can read; a database that cannot be read is skipped with a warning.
-- SUMMARY-ROWS: 20
CREATE TABLE #Result (DatabaseName sysname, RoleName sysname, OwnerName sysname NULL, MemberCount int, Members nvarchar(max), MemberOfRoles nvarchar(max));

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000);
SET @t = N'INSERT INTO #Result (DatabaseName, RoleName, OwnerName, MemberCount, Members, MemberOfRoles)
SELECT DB_NAME(), r.name, USER_NAME(r.owning_principal_id),
       (SELECT COUNT(*) FROM sys.database_role_members AS x WHERE x.role_principal_id = r.principal_id),
       STUFF((SELECT '', '' + m.name FROM sys.database_role_members AS x JOIN sys.database_principals AS m ON m.principal_id = x.member_principal_id
              WHERE x.role_principal_id = r.principal_id FOR XML PATH('''')), 1, 2, ''''),
       STUFF((SELECT '', '' + fr.name FROM sys.database_role_members AS x2 JOIN sys.database_principals AS fr ON fr.principal_id = x2.role_principal_id
              WHERE x2.member_principal_id = r.principal_id FOR XML PATH('''')), 1, 2, '''')
FROM sys.database_principals AS r
WHERE r.type = ''R'' AND ISNULL(r.is_fixed_role, 0) = 0 AND r.name <> ''public'';';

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
