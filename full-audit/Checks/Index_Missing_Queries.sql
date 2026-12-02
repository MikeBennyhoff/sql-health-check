-- Which cached queries carry a missing-index request in their plan, how often they ran and how
-- much they cost, with the equality / inequality / include columns the plan asked for. Ties each Indexes_Missing suggestion to the
-- queries behind it, so a one-off report is not mistaken for a hot query.
-- Load-controlled: plan XML is read only for the @TopQueries most expensive cached statements (by total CPU), never the whole cache.
-- The plan cache is cleared by a restart, a memory squeeze or a DBCC FREEPROCCACHE, so this shows what is cached NOW, not all history.
DECLARE @TopQueries int = 300, @TextChars int = 300;

CREATE TABLE #Top (
    sql_handle varbinary(64), plan_handle varbinary(64), statement_start_offset int, statement_end_offset int, query_hash binary(8),
    execution_count bigint, total_worker_time bigint, total_logical_reads bigint, last_execution_time datetime);

INSERT INTO #Top
SELECT TOP (@TopQueries) qs.sql_handle, qs.plan_handle, qs.statement_start_offset, qs.statement_end_offset, qs.query_hash,
       qs.execution_count, qs.total_worker_time, qs.total_logical_reads, qs.last_execution_time
FROM sys.dm_exec_query_stats AS qs
ORDER BY qs.total_worker_time DESC;

CREATE TABLE #R (
    DatabaseName nvarchar(256) NULL, SchemaName nvarchar(256) NULL, TableName nvarchar(256) NULL, Impact float NULL,
    EqualityColumns nvarchar(max) NULL, InequalityColumns nvarchar(max) NULL, IncludeColumns nvarchar(max) NULL,
    QueryHash binary(8), Executions bigint, TotalCpu_ms bigint, AvgCpu_ms decimal(18,2), TotalReads bigint, LastExecution datetime NULL,
    QueryText nvarchar(max) NULL);

BEGIN TRY
    ;WITH XMLNAMESPACES (DEFAULT 'http://schemas.microsoft.com/sqlserver/2004/07/showplan')
    INSERT INTO #R
    SELECT REPLACE(REPLACE(mi.value('@Database', 'nvarchar(256)'), '[', ''), ']', ''),
           REPLACE(REPLACE(mi.value('@Schema', 'nvarchar(256)'), '[', ''), ']', ''),
           REPLACE(REPLACE(mi.value('@Table', 'nvarchar(256)'), '[', ''), ']', ''),
           mi.value('(../@Impact)[1]', 'float'),
           STUFF((SELECT ', ' + x.c.value('@Name', 'nvarchar(256)') FROM mi.nodes('ColumnGroup[@Usage="EQUALITY"]/Column') AS x(c) FOR XML PATH(''), TYPE).value('.', 'nvarchar(max)'), 1, 2, ''),
           STUFF((SELECT ', ' + x.c.value('@Name', 'nvarchar(256)') FROM mi.nodes('ColumnGroup[@Usage="INEQUALITY"]/Column') AS x(c) FOR XML PATH(''), TYPE).value('.', 'nvarchar(max)'), 1, 2, ''),
           STUFF((SELECT ', ' + x.c.value('@Name', 'nvarchar(256)') FROM mi.nodes('ColumnGroup[@Usage="INCLUDE"]/Column') AS x(c) FOR XML PATH(''), TYPE).value('.', 'nvarchar(max)'), 1, 2, ''),
           t.query_hash, t.execution_count, t.total_worker_time / 1000, CONVERT(decimal(18,2), t.total_worker_time / 1000.0 / NULLIF(t.execution_count, 0)),
           t.total_logical_reads, t.last_execution_time,
           LEFT(SUBSTRING(st.text, (t.statement_start_offset / 2) + 1,
                (CASE WHEN t.statement_end_offset = -1 THEN DATALENGTH(st.text) ELSE t.statement_end_offset END - t.statement_start_offset) / 2 + 1), @TextChars)
    FROM #Top AS t
    CROSS APPLY sys.dm_exec_query_plan(t.plan_handle) AS qp
    CROSS APPLY sys.dm_exec_sql_text(t.sql_handle) AS st
    CROSS APPLY qp.query_plan.nodes('//MissingIndexes/MissingIndexGroup/MissingIndex') AS n(mi)
    WHERE qp.query_plan IS NOT NULL;
END TRY
BEGIN CATCH
    DECLARE @m nvarchar(2000) = N'Missing-index plan scan stopped: ' + ERROR_MESSAGE();
    RAISERROR(N'%s', 10, 1, @m) WITH NOWAIT;
END CATCH

SELECT @C AS ServerLabel, @@SERVERNAME AS ServerName, GETDATE() AS CaptureDate,
       DatabaseName, SchemaName, TableName, Impact, EqualityColumns, InequalityColumns, IncludeColumns,
       CONVERT(varchar(20), QueryHash, 1) AS QueryHash, Executions, TotalCpu_ms, AvgCpu_ms, TotalReads, LastExecution, QueryText
FROM #R
ORDER BY TotalCpu_ms * COALESCE(Impact, 0) DESC;
