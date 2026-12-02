-- DEEPSCAN
-- EST-SECONDS: 90
-- LOAD: Heavy
-- One pass over the plans serves both kinds of finding. Part of the -DeepScan group.
-- Reads the plans of the @TopQueries most CPU-hungry statements in the plan cache and lists, per statement, three kinds of plan finding that decide
-- whether an index is used or helps:
--   * Implicit conversion: a plan-affecting conversion (ConvertIssue "SeekPlan" = the conversion stopped an index seek; "CardinalityEstimate" = it spoiled
--     the row estimate). This is often the REAL reason an index "is not used": the fix is the data type or the query, not a new index;
--   * Key lookup: the plan finds rows in a nonclustered index and then goes back to the table for the other columns, once per row (also RID lookups on a heap).
--     A covering index (add the needed columns as INCLUDE) removes them; see Index_Overlap_Review for what that would overlap;
--   * Large scan: an index or table scan of a table with 100,000+ rows (TableCardinality); a seek or a better index may serve it.
-- Heavy: the plan XML of up to @TopQueries statements is read and parsed. It shows what is in the plan cache NOW (a restart, memory pressure or a
-- DBCC FREEPROCCACHE clears it), not all history. Statements whose plan is too deep to read are skipped. Server-wide: one pass, not per database.
-- SUMMARY-ROWS: 20
DECLARE @TopQueries int = 200, @MinTableRows bigint = 100000, @MaxRows int = 1000;

CREATE TABLE #R (
    FindingType nvarchar(30), DatabaseName sysname NULL, SchemaName sysname NULL, TableName sysname NULL, IndexName sysname NULL, Detail nvarchar(500) NULL,
    EstimateRows float NULL, TableCardinality float NULL, Executions bigint, Total_CPU_Ms decimal(19,1), Avg_CPU_Ms decimal(19,2), QueryText nvarchar(200) NULL);

SELECT TOP (@TopQueries) qs.plan_handle AS ph, MAX(qs.sql_handle) AS sh, SUM(qs.execution_count) AS ex, SUM(qs.total_worker_time) / 1000.0 AS cpu
INTO #T
FROM sys.dm_exec_query_stats AS qs
GROUP BY qs.plan_handle
ORDER BY SUM(qs.total_worker_time) DESC;

SELECT t.ph, t.sh, t.ex, t.cpu, pl.query_plan AS px
INTO #P
FROM #T AS t CROSS APPLY sys.dm_exec_query_plan(t.ph) AS pl
WHERE pl.query_plan IS NOT NULL;

-- The database of each finding is read from the PLAN (the object names in it), not from the session that compiled it: a batch that starts with
-- USE <db> is compiled in the connection's database, and a cross-database query touches several. System databases are left out.
INSERT INTO #R
SELECT TOP (@MaxRows) N'Implicit conversion', e.dbn, NULL, NULL, NULL, LEFT(e.issue + N': ' + e.expr, 500), NULL, NULL,
       p.ex, CONVERT(decimal(19,1), p.cpu), CONVERT(decimal(19,2), p.cpu / NULLIF(p.ex, 0)), LEFT(st.text, 200)
FROM #P AS p
CROSS APPLY p.px.nodes(N'//*:Warnings/*:PlanAffectingConvert') AS w(c)
CROSS APPLY (SELECT w.c.value(N'@ConvertIssue', N'nvarchar(60)') AS issue, w.c.value(N'@Expression', N'nvarchar(400)') AS expr) AS x
CROSS APPLY (SELECT x.issue AS issue, x.expr AS expr,
                    CASE WHEN LEN(x.expr) - LEN(REPLACE(x.expr, N'].[', N'')) >= 9      -- a column named database.schema.table.column; internal statements have shorter names
                         THEN SUBSTRING(x.expr, CHARINDEX(N'[', x.expr) + 1, CHARINDEX(N']', x.expr, CHARINDEX(N'[', x.expr)) - CHARINDEX(N'[', x.expr) - 1) END AS dbn) AS e
OUTER APPLY sys.dm_exec_sql_text(p.sh) AS st
WHERE e.dbn IS NOT NULL AND e.dbn NOT IN (N'master', N'model', N'msdb', N'tempdb', N'mssqlsystemresource')
ORDER BY p.cpu DESC;

INSERT INTO #R
SELECT TOP (@MaxRows) CASE WHEN r.o.value(N'@PhysicalOp', N'nvarchar(60)') = N'RID Lookup' THEN N'RID lookup' ELSE N'Key lookup' END,
       REPLACE(REPLACE(ob.o.value(N'@Database', N'nvarchar(258)'), N'[', N''), N']', N''),
       REPLACE(REPLACE(ob.o.value(N'@Schema', N'nvarchar(258)'), N'[', N''), N']', N''), REPLACE(REPLACE(ob.o.value(N'@Table', N'nvarchar(258)'), N'[', N''), N']', N''),
       REPLACE(REPLACE(ob.o.value(N'@Index', N'nvarchar(258)'), N'[', N''), N']', N''), N'Lookup into ' + COALESCE(REPLACE(REPLACE(ob.o.value(N'@Index', N'nvarchar(258)'), N'[', N''), N']', N''), N'the heap'),
       r.o.value(N'@EstimateRows', N'float'), r.o.value(N'@TableCardinality', N'float'),
       p.ex, CONVERT(decimal(19,1), p.cpu), CONVERT(decimal(19,2), p.cpu / NULLIF(p.ex, 0)), LEFT(st.text, 200)
FROM #P AS p
CROSS APPLY p.px.nodes(N'//*:RelOp[@PhysicalOp="Key Lookup" or @PhysicalOp="RID Lookup"]') AS r(o)
OUTER APPLY r.o.nodes(N'*/*:Object') AS ob(o)
OUTER APPLY sys.dm_exec_sql_text(p.sh) AS st
WHERE REPLACE(REPLACE(ob.o.value(N'@Database', N'nvarchar(258)'), N'[', N''), N']', N'') NOT IN (N'master', N'model', N'msdb', N'tempdb', N'mssqlsystemresource')
ORDER BY p.cpu DESC;

INSERT INTO #R
SELECT TOP (@MaxRows) N'Large scan', REPLACE(REPLACE(ob.o.value(N'@Database', N'nvarchar(258)'), N'[', N''), N']', N''),
       REPLACE(REPLACE(ob.o.value(N'@Schema', N'nvarchar(258)'), N'[', N''), N']', N''), REPLACE(REPLACE(ob.o.value(N'@Table', N'nvarchar(258)'), N'[', N''), N']', N''),
       REPLACE(REPLACE(ob.o.value(N'@Index', N'nvarchar(258)'), N'[', N''), N']', N''), r.o.value(N'@PhysicalOp', N'nvarchar(60)'),
       r.o.value(N'@EstimateRows', N'float'), r.o.value(N'@TableCardinality', N'float'),
       p.ex, CONVERT(decimal(19,1), p.cpu), CONVERT(decimal(19,2), p.cpu / NULLIF(p.ex, 0)), LEFT(st.text, 200)
FROM #P AS p
CROSS APPLY p.px.nodes(N'//*:RelOp[@PhysicalOp="Index Scan" or @PhysicalOp="Clustered Index Scan" or @PhysicalOp="Table Scan"]') AS r(o)
OUTER APPLY r.o.nodes(N'*/*:Object') AS ob(o)
OUTER APPLY sys.dm_exec_sql_text(p.sh) AS st
WHERE r.o.value(N'@TableCardinality', N'float') >= @MinTableRows
  AND NOT (REPLACE(REPLACE(ob.o.value(N'@Table', N'nvarchar(258)'), N'[', N''), N']', N'') LIKE N'sys%' AND COALESCE(ob.o.value(N'@Schema', N'nvarchar(258)'), N'[sys]') = N'[sys]')   -- the system's own tables (the audit's metadata queries scan them)
  AND REPLACE(REPLACE(ob.o.value(N'@Database', N'nvarchar(258)'), N'[', N''), N']', N'') NOT IN (N'master', N'model', N'msdb', N'tempdb', N'mssqlsystemresource')
ORDER BY p.cpu DESC;

SELECT
       FindingType, DatabaseName, SchemaName, TableName, IndexName, Detail, EstimateRows, TableCardinality, Executions, Total_CPU_Ms, Avg_CPU_Ms, QueryText
INTO #Result
FROM #R
ORDER BY Total_CPU_Ms DESC, FindingType;
SELECT * FROM #Result;
