-- Security 4 of 15: users mapped to sa, and who owns each database (dbo actions run as the owner).
-- Read-only. Loops every online database the login can read; a database that cannot be read is skipped with a warning.
-- SUMMARY-ROWS: 20
CREATE TABLE #Result (DatabaseName sysname, Item varchar(40), PrincipalName sysname, Detail nvarchar(400));

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000);
SET @t = N'INSERT INTO #Result (DatabaseName, Item, PrincipalName, Detail)
SELECT DB_NAME(), ''User mapped to sa'', dp.name, ''This database user is the sa login''
FROM sys.database_principals AS dp WHERE dp.sid = 0x01 AND dp.name <> ''dbo''
UNION ALL
SELECT DB_NAME(), ''Database owner'', ISNULL(SUSER_SNAME(d.owner_sid), ''(no login)''),
       CASE WHEN d.owner_sid = 0x01 THEN ''Owned by sa'' ELSE ''Owned by a login other than sa; dbo actions in this database run as that login'' END
FROM sys.databases AS d WHERE d.name = DB_NAME();';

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
