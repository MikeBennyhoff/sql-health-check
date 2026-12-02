-- DEEPSCAN
-- EST-SECONDS: 90
-- LOAD: Heavy
-- Part of the -DeepScan group.
-- Missing-index suggestions VALIDATED against Query Store history. Indexes_Missing and Index_Missing_Queries read the DMVs and the plan cache,
-- which only know what ran since the last restart or cache flush; this reads the plans of the @TopQueries most expensive queries in Query Store
-- over the last @Days days (default 30) and lists the missing-index request each plan carries, with what that query cost IN TOTAL. A suggestion
-- for a query that is expensive in total is worth testing; one for a query that ran twice is not.
--   * Impact is the optimizer's own estimate (percent), not a measurement;
--   * ExistingIndexWithSameLead names an index on the table that already starts with the first equality column: widen that index instead of adding
--     a new one (see Index_Overlap_Review for what a new index would overlap);
--   * a write cost is NOT included here: see Index_Write_Cost before adding anything to a heavily written table.
-- Heavy: Query Store must aggregate its runtime statistics for the window and the plan XML of up to @TopQueries queries is read and parsed.
-- Run it in a quiet window; lower @Days or @TopQueries to ease it. SQL Server 2016+ with Query Store on; other databases return nothing.
-- COVERAGE: QS_OldestInterval / QS_CoverageDays say how far back Query Store really reaches; a window without a month-end misses month-end work.
-- SUMMARY-ROWS: 20
DECLARE @Days int = 30, @TopQueries int = 100;

CREATE TABLE #R (
    DatabaseName sysname, QueryId bigint, PlanId bigint, SchemaName sysname NULL, TableName sysname NULL, Impact float NULL,
    EqualityColumns nvarchar(max) NULL, InequalityColumns nvarchar(max) NULL, IncludeColumns nvarchar(max) NULL, ExistingIndexWithSameLead sysname NULL,
    Executions bigint, Total_Duration_Ms decimal(19,1), Total_CPU_Ms decimal(19,1), QueryText nvarchar(200) NULL,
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
    SELECT TOP (@TopQueries) p.query_id AS qid, SUM(rs.count_executions) AS ex,
           SUM(rs.count_executions * rs.avg_duration) / 1000.0 AS totdur, SUM(rs.count_executions * rs.avg_cpu_time) / 1000.0 AS totcpu, MAX(q.query_text_id) AS tid
    INTO #Q
    FROM sys.query_store_runtime_stats AS rs
    JOIN sys.query_store_runtime_stats_interval AS iv ON iv.runtime_stats_interval_id = rs.runtime_stats_interval_id
    JOIN sys.query_store_plan AS p ON p.plan_id = rs.plan_id
    JOIN sys.query_store_query AS q ON q.query_id = p.query_id
    WHERE iv.start_time >= DATEADD(DAY, -@Days, SYSDATETIMEOFFSET())
    GROUP BY p.query_id
    ORDER BY SUM(rs.count_executions * rs.avg_duration) DESC;

    SELECT p.plan_id AS pid, p.query_id AS qid, TRY_CAST(p.query_plan AS xml) AS px
    INTO #P
    FROM sys.query_store_plan AS p JOIN #Q AS q ON q.qid = p.query_id
    WHERE p.query_plan IS NOT NULL AND CHARINDEX(N~MissingIndexGroup~, p.query_plan) > 0;

    INSERT INTO #R
    SELECT DISTINCT DB_NAME(), x.qid, x.pid, mi.sch, mi.tbl, mi.impact, mi.eq, mi.ineq, mi.inc,
           (SELECT TOP (1) i.name FROM sys.indexes AS i
            JOIN sys.index_columns AS ic ON ic.object_id = i.object_id AND ic.index_id = i.index_id AND ic.key_ordinal = 1
            JOIN sys.columns AS c ON c.object_id = ic.object_id AND c.column_id = ic.column_id
            WHERE i.object_id = OBJECT_ID(QUOTENAME(mi.sch) + N~.~ + QUOTENAME(mi.tbl)) AND i.index_id > 0 AND i.is_hypothetical = 0 AND c.name = mi.lead),
           q.ex, CONVERT(decimal(19,1), q.totdur), CONVERT(decimal(19,1), q.totcpu), LEFT(qt.query_sql_text, 200), @oldest, DATEDIFF(DAY, @oldest, SYSDATETIMEOFFSET())
    FROM #P AS x
    JOIN #Q AS q ON q.qid = x.qid
    CROSS APPLY x.px.nodes(N~//*:MissingIndexGroup~) AS g(gr)
    CROSS APPLY g.gr.nodes(N~*:MissingIndex~) AS m(mi0)
    CROSS APPLY (SELECT
        REPLACE(REPLACE(m.mi0.value(N~@Schema~, N~nvarchar(258)~), N~[~, N~~), N~]~, N~~) AS sch,
        REPLACE(REPLACE(m.mi0.value(N~@Table~, N~nvarchar(258)~), N~[~, N~~), N~]~, N~~) AS tbl,
        g.gr.value(N~@Impact~, N~float~) AS impact,
        REPLACE(REPLACE(m.mi0.value(N~(*:ColumnGroup[@Usage="EQUALITY"]/*:Column/@Name)[1]~, N~nvarchar(258)~), N~[~, N~~), N~]~, N~~) AS lead,
        STUFF((SELECT N~, ~ + REPLACE(REPLACE(c.col.value(N~@Name~, N~nvarchar(258)~), N~[~, N~~), N~]~, N~~) FROM m.mi0.nodes(N~*:ColumnGroup[@Usage="EQUALITY"]/*:Column~) AS c(col) FOR XML PATH(~~), TYPE).value(N~.~, N~nvarchar(max)~), 1, 2, N~~) AS eq,
        STUFF((SELECT N~, ~ + REPLACE(REPLACE(c.col.value(N~@Name~, N~nvarchar(258)~), N~[~, N~~), N~]~, N~~) FROM m.mi0.nodes(N~*:ColumnGroup[@Usage="INEQUALITY"]/*:Column~) AS c(col) FOR XML PATH(~~), TYPE).value(N~.~, N~nvarchar(max)~), 1, 2, N~~) AS ineq,
        STUFF((SELECT N~, ~ + REPLACE(REPLACE(c.col.value(N~@Name~, N~nvarchar(258)~), N~[~, N~~), N~]~, N~~) FROM m.mi0.nodes(N~*:ColumnGroup[@Usage="INCLUDE"]/*:Column~) AS c(col) FOR XML PATH(~~), TYPE).value(N~.~, N~nvarchar(max)~), 1, 2, N~~) AS inc
        ) AS mi
    LEFT JOIN sys.query_store_query_text AS qt ON qt.query_text_id = q.tid;
END';
    SET @sql = N'USE ' + QUOTENAME(@db) + N'; ' + REPLACE(@t, N'~', N'''');
    BEGIN TRY
        EXEC sys.sp_executesql @sql, N'@Days int, @TopQueries int', @Days = @Days, @TopQueries = @TopQueries;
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
       DatabaseName, QueryId, PlanId, SchemaName, TableName, Impact, EqualityColumns, InequalityColumns, IncludeColumns, ExistingIndexWithSameLead,
       Executions, Total_Duration_Ms, Total_CPU_Ms, QueryText, QS_OldestInterval, QS_CoverageDays
INTO #Result
FROM #R
ORDER BY Total_Duration_Ms DESC, Impact DESC;
SELECT * FROM #Result;
