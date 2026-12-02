-- Last good DBCC CHECKDB per database, read from the database header (DBCC DBINFO).
-- Read-only.
-- SUMMARY-ROWS: 20
CREATE TABLE #Result (DatabaseName sysname, LastGoodCheckDb datetime NULL, DaysAgo int NULL, IsSystemDb bit);
CREATE TABLE #info (ParentObject varchar(255), Object varchar(255), Field varchar(255), Value varchar(255));

DECLARE @db sysname, @did int, @m nvarchar(2000), @v varchar(255);
DECLARE dbc CURSOR LOCAL FAST_FORWARD FOR
    SELECT name, database_id FROM sys.databases WHERE database_id <> 2 AND state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1 ORDER BY name;
OPEN dbc;
FETCH NEXT FROM dbc INTO @db, @did;
WHILE @@FETCH_STATUS = 0
BEGIN
    BEGIN TRY
        DELETE FROM #info;
        INSERT INTO #info EXEC (N'DBCC DBINFO (' + N'''' + @db + N''') WITH TABLERESULTS, NO_INFOMSGS');
        SET @v = (SELECT TOP (1) Value FROM #info WHERE Field = 'dbi_dbccLastKnownGood');
        INSERT INTO #Result
        SELECT @db, CASE WHEN @v IS NULL OR @v LIKE '1900-01-01%' THEN NULL ELSE CONVERT(datetime, LEFT(@v, 23), 121) END,
               CASE WHEN @v IS NULL OR @v LIKE '1900-01-01%' THEN NULL ELSE DATEDIFF(DAY, CONVERT(datetime, LEFT(@v, 23), 121), GETDATE()) END,
               CASE WHEN @did <= 4 THEN 1 ELSE 0 END;
    END TRY
    BEGIN CATCH
        SET @m = N'Database ' + @db + N' skipped: ' + ERROR_MESSAGE();
        RAISERROR(N'%s', 10, 1, @m) WITH NOWAIT;
    END CATCH
    FETCH NEXT FROM dbc INTO @db, @did;
END
CLOSE dbc;
DEALLOCATE dbc;

SELECT * FROM #Result;
