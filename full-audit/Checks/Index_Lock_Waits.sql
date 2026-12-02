-- Which indexes the locking pain lands on: row-lock and page-lock waits, lock promotion (escalation) attempts and successes, and page latch waits,
-- per index, from sys.dm_db_index_operational_stats. Ties the index review to the blocking work: an index with high lock waits, or one that keeps
-- escalating, is a better tuning target than one that is merely large; dropping a lightly used index with many writes can also reduce blocking.
-- Counters restart with the instance (UptimeDays on every row); they are totals since then, not a rate. AllowRowLocks / AllowPageLocks = 0 on a hot
-- index is a common cause of escalation (see Index_Lock_Settings).
-- Load-controlled, metadata only (in-memory counters, no index pages): indexes with any lock wait or lock promotion attempt; the @MaxPerDb with the
-- most total lock-wait time per database (default 200); if a database has more, the check finishes as PARTIAL and says so.
-- SUMMARY-ROWS: 20
DECLARE @MaxPerDb int = 200;

CREATE TABLE #R (
    DatabaseName sysname, SchemaName sysname, TableName sysname, IndexName sysname NULL, IndexType nvarchar(60),
    Row_Lock_Count bigint, Row_Lock_Wait_Count bigint, Row_Lock_Wait_Ms bigint, Page_Lock_Count bigint, Page_Lock_Wait_Count bigint, Page_Lock_Wait_Ms bigint,
    Lock_Promotion_Attempts bigint, Lock_Promotions bigint, Page_Latch_Wait_Count bigint, Page_Latch_Wait_Ms bigint,
    Page_IOLatch_Wait_Count bigint, Page_IOLatch_Wait_Ms bigint, AllowRowLocks bit NULL, AllowPageLocks bit NULL);

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000), @n int;
DECLARE dbc CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases WHERE database_id > 4 AND state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1 ORDER BY name;
OPEN dbc;
FETCH NEXT FROM dbc INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @t = N'
SELECT TOP (@MaxPerDb) DB_NAME() AS d, sc.name AS s, o.name AS t, COALESCE(i.name, N~(heap)~) AS i, i.type_desc AS ty,
       SUM(os.row_lock_count) AS c1, SUM(os.row_lock_wait_count) AS c2, SUM(os.row_lock_wait_in_ms) AS c3,
       SUM(os.page_lock_count) AS c4, SUM(os.page_lock_wait_count) AS c5, SUM(os.page_lock_wait_in_ms) AS c6,
       SUM(os.index_lock_promotion_attempt_count) AS c7, SUM(os.index_lock_promotion_count) AS c8,
       SUM(os.page_latch_wait_count) AS c9, SUM(os.page_latch_wait_in_ms) AS c10, SUM(os.page_io_latch_wait_count) AS c11, SUM(os.page_io_latch_wait_in_ms) AS c12,
       MAX(CONVERT(int, i.allow_row_locks)) AS c13, MAX(CONVERT(int, i.allow_page_locks)) AS c14
INTO #X
FROM sys.dm_db_index_operational_stats(DB_ID(), NULL, NULL, NULL) AS os
JOIN sys.indexes AS i ON i.object_id = os.object_id AND i.index_id = os.index_id
JOIN sys.objects AS o ON o.object_id = i.object_id AND o.type = ~U~ AND o.is_ms_shipped = 0
JOIN sys.schemas AS sc ON sc.schema_id = o.schema_id
GROUP BY sc.name, o.name, i.name, i.type_desc
HAVING SUM(os.row_lock_wait_in_ms) + SUM(os.page_lock_wait_in_ms) > 0 OR SUM(os.index_lock_promotion_attempt_count) > 0
ORDER BY SUM(os.row_lock_wait_in_ms) + SUM(os.page_lock_wait_in_ms) DESC;
SELECT @n = @@ROWCOUNT;
INSERT INTO #R SELECT * FROM #X;';
    SET @sql = N'USE ' + QUOTENAME(@db) + N'; ' + REPLACE(@t, N'~', N'''');
    BEGIN TRY
        SET @n = 0;
        EXEC sys.sp_executesql @sql, N'@MaxPerDb int, @n int OUTPUT', @MaxPerDb = @MaxPerDb, @n = @n OUTPUT;
        IF @n >= @MaxPerDb
        BEGIN
            SET @m = N'Database ' + @db + N' has at least ' + CONVERT(nvarchar(20), @MaxPerDb) + N' indexes with lock waits; only the worst ' + CONVERT(nvarchar(20), @MaxPerDb) + N' were listed.';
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

SELECT
       DATEDIFF(DAY, (SELECT sqlserver_start_time FROM sys.dm_os_sys_info), GETDATE()) AS UptimeDays,
       DatabaseName, SchemaName, TableName, IndexName, IndexType,
       Row_Lock_Wait_Ms + Page_Lock_Wait_Ms AS Total_Lock_Wait_Ms,
       Row_Lock_Count, Row_Lock_Wait_Count, Row_Lock_Wait_Ms, Page_Lock_Count, Page_Lock_Wait_Count, Page_Lock_Wait_Ms,
       Lock_Promotion_Attempts, Lock_Promotions, Page_Latch_Wait_Count, Page_Latch_Wait_Ms, Page_IOLatch_Wait_Count, Page_IOLatch_Wait_Ms,
       AllowRowLocks, AllowPageLocks
INTO #Result
FROM #R
ORDER BY Total_Lock_Wait_Ms DESC;
SELECT * FROM #Result;
