-- Query Store forced plans and the indexes they use. A forced plan names specific indexes: disable or drop one of them and the forced plan can no
-- longer be applied (Query Store counts the failure and the query silently runs on whatever plan the optimizer picks, usually a slower one). Run this
-- before any disable batch and compare IndexName against the batch list: IndexExists = 0 or IndexIsDisabled = 1 means the forced plan is ALREADY
-- failing for that index. One row per forced plan and index; a plan whose XML could not be read has no index name and says so.
-- Read-only; SQL Server 2016+ with Query Store on. Forced plans are few, so the load is small (only those plans' XML is read).
-- Not covered: plan guides, and plans forced by hints in application code.
-- SUMMARY-ROWS: 20
CREATE TABLE #R (
    DatabaseName sysname, PlanId bigint, QueryId bigint, ForceFailureCount bigint, LastForceFailureReason nvarchar(128) NULL, LastExecution datetimeoffset NULL,
    SchemaName sysname NULL, TableName sysname NULL, IndexName sysname NULL, IndexExists bit NULL, IndexIsDisabled bit NULL,
    Index_Reads bigint NULL, Index_Writes bigint NULL, Note nvarchar(60) NULL, QueryText nvarchar(200) NULL);

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000);
DECLARE dbc CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases WHERE database_id > 4 AND state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1 ORDER BY name;
OPEN dbc;
FETCH NEXT FROM dbc INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @t = N'
IF OBJECT_ID(N~sys.query_store_plan~) IS NOT NULL AND EXISTS (SELECT 1 FROM sys.database_query_store_options WHERE actual_state IN (1, 2))
BEGIN
    SELECT p.plan_id AS pid, p.query_id AS qid, p.force_failure_count AS ffc, p.last_force_failure_reason_desc AS ffr, p.last_execution_time AS lastex,
           TRY_CAST(p.query_plan AS xml) AS px, q.query_text_id AS tid
    INTO #P
    FROM sys.query_store_plan AS p JOIN sys.query_store_query AS q ON q.query_id = p.query_id
    WHERE p.is_forced_plan = 1;
    INSERT INTO #R
    SELECT DISTINCT DB_NAME(), x.pid, x.qid, x.ffc, x.ffr, x.lastex, ref.sch, ref.tbl, ref.idx,
           CASE WHEN ref.idx IS NULL THEN NULL WHEN i.index_id IS NULL THEN 0 ELSE 1 END, i.is_disabled,
           COALESCE(u.user_seeks + u.user_scans + u.user_lookups, 0), COALESCE(u.user_updates, 0),
           CASE WHEN x.px IS NULL THEN N~Plan XML not readable~ WHEN ref.idx IS NULL THEN N~Plan names no index~ END, LEFT(qt.query_sql_text, 200)
    FROM #P AS x
    OUTER APPLY (SELECT REPLACE(REPLACE(n.o.value(~@Schema~, ~nvarchar(258)~), N~[~, N~~), N~]~, N~~) AS sch,
                        REPLACE(REPLACE(n.o.value(~@Table~, ~nvarchar(258)~), N~[~, N~~), N~]~, N~~) AS tbl,
                        REPLACE(REPLACE(n.o.value(~@Index~, ~nvarchar(258)~), N~[~, N~~), N~]~, N~~) AS idx
                 FROM x.px.nodes(N~//*:Object[@Index]~) AS n(o)) AS ref
    LEFT JOIN sys.indexes AS i ON ref.idx IS NOT NULL AND i.name = ref.idx AND i.object_id = OBJECT_ID(QUOTENAME(ref.sch) + N~.~ + QUOTENAME(ref.tbl))
    LEFT JOIN sys.dm_db_index_usage_stats AS u ON u.database_id = DB_ID() AND u.object_id = i.object_id AND u.index_id = i.index_id
    LEFT JOIN sys.query_store_query_text AS qt ON qt.query_text_id = x.tid;
END';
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

SELECT
       DatabaseName, PlanId, QueryId, ForceFailureCount, LastForceFailureReason, LastExecution, SchemaName, TableName, IndexName, IndexExists, IndexIsDisabled,
       Index_Reads, Index_Writes, Note, QueryText
INTO #Result
FROM #R
ORDER BY IndexExists, IndexIsDisabled DESC, DatabaseName, PlanId;
SELECT * FROM #Result;
