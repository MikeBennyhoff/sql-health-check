-- The most expensive queries recorded by Query Store over the last @Days days (default 30), per database where Query Store is on (SQL Server 2016+):
-- total and average duration, CPU, logical reads, executions, the number of different plans, and whether any plan is forced. This is the history the
-- plan cache cannot give (a cache is cleared by a restart or memory pressure), and it is what a missing-index suggestion should be tested against: an
-- index is worth adding for a query that is expensive in total, not for one that ran once.
-- COVERAGE: QS_OldestInterval and QS_CoverageDays say how far back Query Store really reaches in that database. If the window does not span a month-end,
-- a month-end workload is missing from this list: say so before trusting it. Times in ms; QS stores microseconds.
-- Load-controlled: only the @TopN (default 25) queries by total duration per database are returned, but Query Store must aggregate its runtime
-- statistics for the window to find them, which can take a while on a busy or very large store; lower @Days to ease it.
-- SUMMARY-ROWS: 20
DECLARE @Days int = 30, @TopN int = 25;

CREATE TABLE #R (
    DatabaseName sysname, QueryId bigint, ObjectName nvarchar(300) NULL, Executions bigint, Total_Duration_Ms decimal(19,1), Avg_Duration_Ms decimal(19,2),
    Total_CPU_Ms decimal(19,1), Avg_Logical_Reads decimal(19,1), Plans int, HasForcedPlan bit, Last_Execution datetimeoffset NULL, QueryText nvarchar(300) NULL,
    QS_OldestInterval datetimeoffset NULL, QS_CoverageDays int NULL);

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000);
DECLARE dbc CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases WHERE database_id > 4 AND state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1 ORDER BY name;
OPEN dbc;
FETCH NEXT FROM dbc INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @t = N'
IF OBJECT_ID(N~sys.database_query_store_options~) IS NOT NULL
   AND EXISTS (SELECT 1 FROM sys.database_query_store_options WHERE actual_state IN (1, 2))
BEGIN
    DECLARE @oldest datetimeoffset = (SELECT MIN(start_time) FROM sys.query_store_runtime_stats_interval);
    SELECT TOP (@TopN) p.query_id AS qid, q.object_id AS oid,
           SUM(rs.count_executions) AS ex, SUM(rs.count_executions * rs.avg_duration) / 1000.0 AS totdur,
           SUM(rs.count_executions * rs.avg_cpu_time) / 1000.0 AS totcpu, SUM(rs.count_executions * rs.avg_logical_io_reads) AS totreads,
           COUNT(DISTINCT rs.plan_id) AS pl, MAX(CONVERT(int, p.is_forced_plan)) AS forced, MAX(rs.last_execution_time) AS lastex, q.query_text_id AS tid
    INTO #A
    FROM sys.query_store_runtime_stats AS rs
    JOIN sys.query_store_runtime_stats_interval AS iv ON iv.runtime_stats_interval_id = rs.runtime_stats_interval_id
    JOIN sys.query_store_plan AS p ON p.plan_id = rs.plan_id
    JOIN sys.query_store_query AS q ON q.query_id = p.query_id
    WHERE iv.start_time >= DATEADD(DAY, -@Days, SYSDATETIMEOFFSET())
    GROUP BY p.query_id, q.object_id, q.query_text_id
    ORDER BY SUM(rs.count_executions * rs.avg_duration) DESC;
    INSERT INTO #R
    SELECT DB_NAME(), a.qid,
           CASE WHEN a.oid <> 0 THEN OBJECT_SCHEMA_NAME(a.oid) + N~.~ + OBJECT_NAME(a.oid) ELSE N~(ad hoc / no object)~ END,
           a.ex, CONVERT(decimal(19,1), a.totdur), CONVERT(decimal(19,2), a.totdur / NULLIF(a.ex, 0)), CONVERT(decimal(19,1), a.totcpu),
           CONVERT(decimal(19,1), a.totreads / NULLIF(a.ex, 0)), a.pl, a.forced, a.lastex, LEFT(qt.query_sql_text, 300),
           @oldest, DATEDIFF(DAY, @oldest, SYSDATETIMEOFFSET())
    FROM #A AS a LEFT JOIN sys.query_store_query_text AS qt ON qt.query_text_id = a.tid;
END';
    SET @sql = N'USE ' + QUOTENAME(@db) + N'; ' + REPLACE(@t, N'~', N'''');
    BEGIN TRY
        EXEC sys.sp_executesql @sql, N'@Days int, @TopN int', @Days = @Days, @TopN = @TopN;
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
       DatabaseName, QueryId, ObjectName, Executions, Total_Duration_Ms, Avg_Duration_Ms, Total_CPU_Ms, Avg_Logical_Reads, Plans, HasForcedPlan,
       Last_Execution, QueryText, QS_OldestInterval, QS_CoverageDays
INTO #Result
FROM #R
ORDER BY DatabaseName, Total_Duration_Ms DESC;
SELECT * FROM #Result;
