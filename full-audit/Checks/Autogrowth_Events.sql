-- Data and log file autogrowth and shrink events in the last 7 days, from the default trace.
-- Read-only.
-- SUMMARY-ROWS: 20
CREATE TABLE #Result (DatabaseName nvarchar(128) NULL, EventName varchar(40), EventDate date, Events int, TotalDurationMs bigint NULL, GrowthMB bigint NULL);
DECLARE @path nvarchar(520), @m nvarchar(2000);
-- the folder of the default trace + log.trc (reads every rollover file); a Linux path uses / instead of \
SELECT @path = REVERSE(SUBSTRING(REVERSE(path), CHARINDEX(CASE WHEN path LIKE N'%\%' THEN N'\' ELSE N'/' END, REVERSE(path)), 260)) + N'log.trc' FROM sys.traces WHERE is_default = 1;

IF @path IS NULL
BEGIN
    SET @m = N'The default trace is switched off, so growth events were not read.';
    RAISERROR(N'%s', 10, 1, @m) WITH NOWAIT;
END
ELSE
    INSERT INTO #Result
    SELECT t.DatabaseName,
           CASE t.EventClass WHEN 92 THEN 'Data file auto grow' WHEN 93 THEN 'Log file auto grow' WHEN 94 THEN 'Data file shrink' ELSE 'Log file shrink' END,
           CONVERT(date, t.StartTime), COUNT(*), SUM(t.Duration) / 1000,
           SUM(CASE WHEN t.EventClass IN (92, 93) THEN t.IntegerData * 8 / 1024 ELSE 0 END)
    FROM sys.fn_trace_gettable(@path, DEFAULT) AS t
    WHERE t.EventClass IN (92, 93, 94, 95) AND t.StartTime >= DATEADD(DAY, -7, GETDATE())
    GROUP BY t.DatabaseName, t.EventClass, CONVERT(date, t.StartTime);

-- Managed Instance: the trace names a user database by its physical (GUID) name and also records Azure's own internal databases
-- (replicatedmaster, model_replicatedmaster...). Show the real name; drop the internal ones; an unmatched GUID is kept, not hidden.
IF CONVERT(int, SERVERPROPERTY('EngineEdition')) = 8
    EXEC (N'UPDATE r SET DatabaseName = d.name FROM #Result AS r JOIN sys.databases AS d ON d.physical_database_name = r.DatabaseName;
DELETE FROM #Result WHERE DatabaseName NOT IN (SELECT name FROM sys.databases) AND DatabaseName NOT LIKE N''%-%-%-%-%'';
SELECT DatabaseName, EventName, EventDate, SUM(Events) AS Events, SUM(TotalDurationMs) AS TotalDurationMs, SUM(GrowthMB) AS GrowthMB INTO #Merged
FROM #Result GROUP BY DatabaseName, EventName, EventDate;
DELETE FROM #Result; INSERT INTO #Result SELECT * FROM #Merged;');

SELECT * FROM #Result;
