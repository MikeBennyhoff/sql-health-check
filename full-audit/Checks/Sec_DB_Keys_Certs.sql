-- Security 14 of 15: symmetric keys not using AES, and asymmetric keys or certificates under 2048 bits or expired.
-- Read-only. Loops every online database the login can read; a database that cannot be read is skipped with a warning.
-- SUMMARY-ROWS: 20
CREATE TABLE #Result (DatabaseName sysname, ObjectType varchar(30), ObjectName sysname, Algorithm nvarchar(60) NULL, KeyLength int NULL, ExpiryDate datetime NULL, Finding nvarchar(200));

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000), @kl nvarchar(30);
SET @kl = CASE WHEN COL_LENGTH(N'sys.certificates', N'key_length') IS NOT NULL THEN N'c.key_length' ELSE N'CONVERT(int, NULL)' END;
SET @t = N'INSERT INTO #Result (DatabaseName, ObjectType, ObjectName, Algorithm, KeyLength, ExpiryDate, Finding)
SELECT DB_NAME(), ''Symmetric key'', k.name, k.algorithm_desc, k.key_length, NULL, CASE WHEN k.algorithm_desc LIKE ''AES%'' THEN '''' ELSE ''Not AES'' END
FROM sys.symmetric_keys AS k WHERE k.name NOT LIKE ''##%''
UNION ALL
SELECT DB_NAME(), ''Asymmetric key'', a.name, a.algorithm_desc, a.key_length, NULL, CASE WHEN a.key_length < 2048 THEN ''Key shorter than 2048 bits'' ELSE '''' END
FROM sys.asymmetric_keys AS a
UNION ALL
SELECT DB_NAME(), ''Certificate'', c.name, NULL, @@KEYLEN@@, c.expiry_date,
       CASE WHEN c.expiry_date < GETDATE() THEN ''Expired'' WHEN @@KEYLEN@@ < 2048 THEN ''Key shorter than 2048 bits'' ELSE '''' END
FROM sys.certificates AS c WHERE c.name NOT LIKE ''##%'';';
SET @t = REPLACE(@t, N'@@KEYLEN@@', @kl);
DECLARE dbc CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases WHERE database_id <> 2 AND state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1 ORDER BY name;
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
