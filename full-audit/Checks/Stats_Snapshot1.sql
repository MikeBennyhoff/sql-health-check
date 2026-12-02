-- Returns one row per database (statistics, how many are older than
-- 90 days, how many have more than 100,000 changes since their last update) instead of one row per statistic and column.
CREATE TABLE #Stats (DatabaseName NVARCHAR(128), StatCount INT, Over90Days INT, HighModification INT);

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000);
DECLARE dbc CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases WHERE database_id > 4 AND state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1 ORDER BY name;
OPEN dbc;
FETCH NEXT FROM dbc INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @t = N'INSERT INTO #Stats
SELECT DB_NAME(), COUNT(*),
       SUM(CASE WHEN DATEDIFF(DAY, STATS_DATE(s.[object_id], s.stats_id), GETDATE()) > 90 THEN 1 ELSE 0 END),
       SUM(CASE WHEN dsp.modification_counter > 100000 THEN 1 ELSE 0 END)
FROM sys.stats AS s
CROSS APPLY sys.dm_db_stats_properties(s.[object_id], s.stats_id) AS dsp
WHERE OBJECTPROPERTY(s.[object_id], ~IsUserTable~) = 1
  AND (s.auto_created = 1 OR s.user_created = 1);';
    SET @sql = N'USE ' + QUOTENAME(@db) + N'; ' + REPLACE(@t, N'~', N'''');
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

SELECT @C AS ServerLabel, @@SERVERNAME AS ServerName, GETDATE() AS CaptureDate, *
FROM #Stats
ORDER BY StatCount DESC;
