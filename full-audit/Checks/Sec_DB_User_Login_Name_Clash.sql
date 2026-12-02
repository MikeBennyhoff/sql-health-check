-- Security 5 of 15: database users that share a name with a server login that has a different SID.
-- Read-only. Loops every online database the login can read; a database that cannot be read is skipped with a warning.
-- SUMMARY-ROWS: 20
CREATE TABLE #Result (DatabaseName sysname, UserName sysname, UserType nvarchar(60), UserSidHex varchar(100), LoginSidHex varchar(100));

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000);
SET @t = N'INSERT INTO #Result (DatabaseName, UserName, UserType, UserSidHex, LoginSidHex)
SELECT DB_NAME(), dp.name, dp.type_desc, CONVERT(varchar(100), dp.sid, 1), CONVERT(varchar(100), sp.sid, 1)
FROM sys.database_principals AS dp
JOIN master.sys.server_principals AS sp ON sp.name COLLATE DATABASE_DEFAULT = dp.name COLLATE DATABASE_DEFAULT
WHERE dp.type IN (''S'', ''U'', ''G'') AND dp.sid <> sp.sid AND dp.name NOT IN (''dbo'', ''guest'', ''sys'', ''INFORMATION_SCHEMA'');';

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
