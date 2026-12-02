-- What index maintenance actually did, per index, over the last @Days days (default 90): how many times it was rebuilt or reorganized, how many of
-- those runs failed, the first and last run, and the time spent. Read from the log table that Ola Hallengren's maintenance solution writes
-- (dbo.CommandLog, in whichever database it was installed in: master and every user database are searched). Use it two ways: an index that is
-- rebuilt every night but never read is a double saving when it goes; and the maintenance job should not be rebuilding an index that is about to be
-- disabled (a rebuild of a disabled index re-enables it).
-- Not covered: maintenance done by SQL Server maintenance plans or custom jobs (their history does not name the index), and a server where the
-- solution is not installed returns no rows (that is "not found", not "no maintenance was done").
-- Load-controlled: reads only the log table; the @MaxPerDb indexes with the most maintenance time per CommandLog database (default 300); if more,
-- the check finishes as PARTIAL and says so.
-- SUMMARY-ROWS: 20
DECLARE @Days int = 90, @MaxPerDb int = 300;

CREATE TABLE #R (
    CommandLogDatabase sysname, DatabaseName sysname NULL, SchemaName sysname NULL, ObjectName sysname NULL, IndexName sysname NULL, Action nvarchar(30),
    Runs int, FailedRuns int, FirstRun datetime NULL, LastRun datetime NULL, AvgDuration_Sec int NULL, TotalDuration_Sec bigint NULL);

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000), @n int;
DECLARE dbc CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases WHERE (database_id > 4 OR name = N'master') AND state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1 ORDER BY name;
OPEN dbc;
FETCH NEXT FROM dbc INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @t = N'
IF OBJECT_ID(N~dbo.CommandLog~) IS NOT NULL
BEGIN
    SELECT TOP (@MaxPerDb) DB_NAME() AS cd, l.DatabaseName, l.SchemaName, l.ObjectName, l.IndexName, a.Action,
           COUNT(*) AS Runs, SUM(CASE WHEN l.ErrorNumber <> 0 THEN 1 ELSE 0 END) AS FailedRuns, MIN(l.StartTime) AS FirstRun, MAX(l.StartTime) AS LastRun,
           AVG(DATEDIFF(SECOND, l.StartTime, l.EndTime)) AS AvgSec, SUM(CONVERT(bigint, DATEDIFF(SECOND, l.StartTime, l.EndTime))) AS TotalSec
    INTO #X
    FROM dbo.CommandLog AS l
    CROSS APPLY (SELECT CASE WHEN l.CommandType = N~UPDATE_STATISTICS~ THEN N~UPDATE STATISTICS~
                             WHEN l.Command LIKE N~%REORGANIZE%~ THEN N~REORGANIZE~
                             WHEN l.Command LIKE N~%REBUILD%~ THEN N~REBUILD~ ELSE l.CommandType END AS Action) AS a
    WHERE l.CommandType IN (N~ALTER_INDEX~, N~UPDATE_STATISTICS~) AND l.StartTime >= DATEADD(DAY, -@Days, GETDATE())
    GROUP BY l.DatabaseName, l.SchemaName, l.ObjectName, l.IndexName, a.Action
    ORDER BY SUM(CONVERT(bigint, DATEDIFF(SECOND, l.StartTime, l.EndTime))) DESC;
    SELECT @n = @@ROWCOUNT;
    INSERT INTO #R SELECT * FROM #X;
END';
    SET @sql = N'USE ' + QUOTENAME(@db) + N'; ' + REPLACE(@t, N'~', N'''');
    BEGIN TRY
        SET @n = 0;
        EXEC sys.sp_executesql @sql, N'@Days int, @MaxPerDb int, @n int OUTPUT', @Days = @Days, @MaxPerDb = @MaxPerDb, @n = @n OUTPUT;
        IF @n >= @MaxPerDb
        BEGIN
            SET @m = N'CommandLog in ' + @db + N' has at least ' + CONVERT(nvarchar(20), @MaxPerDb) + N' indexes with maintenance; only the ' + CONVERT(nvarchar(20), @MaxPerDb) + N' with the most time were listed.';
            RAISERROR(N'%s', 10, 1, @m) WITH NOWAIT;
        END
    END TRY
    BEGIN CATCH
        SET @m = N'Database ' + @db + N' skipped: ' + ERROR_MESSAGE();
        RAISERROR(N'%s', 10, 1, @m) WITH NOWAIT;
    END CATCH
    FETCH NEXT FROM dbc INTO @db;
END
CLOSE dbc;
DEALLOCATE dbc;

SELECT @Days AS WindowDays,
       CommandLogDatabase, DatabaseName, SchemaName, ObjectName, IndexName, Action, Runs, FailedRuns, FirstRun, LastRun, AvgDuration_Sec, TotalDuration_Sec
INTO #Result
FROM #R
ORDER BY TotalDuration_Sec DESC;
SELECT * FROM #Result;
