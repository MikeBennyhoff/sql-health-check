-- Security 15 of 15: user CLR assemblies, signed modules and database audit specifications.
-- Read-only. Loops every online database the login can read; a database that cannot be read is skipped with a warning.
-- SUMMARY-ROWS: 20
CREATE TABLE #Result (DatabaseName sysname, ItemType varchar(40), ItemName nvarchar(400), Detail nvarchar(400));

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000);
SET @t = N'INSERT INTO #Result (DatabaseName, ItemType, ItemName, Detail)
SELECT DB_NAME(), ''CLR assembly'', a.name, a.permission_set_desc + '' / '' + ISNULL(a.clr_name, '''') FROM sys.assemblies AS a WHERE a.is_user_defined = 1
UNION ALL
SELECT DB_NAME(), ''Signed module'', OBJECT_SCHEMA_NAME(cp.major_id) + ''.'' + OBJECT_NAME(cp.major_id), cp.crypt_type_desc FROM sys.crypt_properties AS cp WHERE cp.class = 1
UNION ALL
SELECT DB_NAME(), ''Database audit specification'', s.name, CASE WHEN s.is_state_enabled = 1 THEN ''Enabled'' ELSE ''Disabled'' END FROM sys.database_audit_specifications AS s;';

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
