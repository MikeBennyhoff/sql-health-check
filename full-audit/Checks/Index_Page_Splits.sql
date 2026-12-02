-- DEEPSCAN
-- EST-SECONDS: 30
-- LOAD: Medium
-- Part of the -DeepScan group.
-- Page splits and last-page insert contention, from sys.dm_db_index_operational_stats (in-memory counters, no index pages read):
--   * Leaf_Allocations: new leaf pages allocated. Some are normal growth; a high count against few inserts, or on an index that is NOT growing at
--     the end, is page splitting (Allocations_Per_1000_Inserts shows it). Splits fragment the index, grow the log and are what a lower fill factor
--     is meant to prevent (see Index_Fill_Factor);
--   * NonLeaf_Allocations: splits that reach the upper levels of the index;
--   * Page_Latch_Wait_Ms: time spent waiting on in-memory page latches. A very high figure on a clustered index whose first key column is an
--     IDENTITY (LastPageHotspotSuspected = 1) is the classic last-page insert hot spot (PAGELATCH_EX on the newest page).
-- Totals since the last restart (UptimeDays on every row), not a rate. Listed when an index has @MinAllocations (default 1,000) or more leaf allocations,
-- or @MinLatchMs (default 10,000 ms) of latch waiting; the @MaxPerDb worst per database (default 300); if a database has more, the check finishes as PARTIAL.
-- SUMMARY-ROWS: 20
DECLARE @MinAllocations bigint = 1000, @MinLatchMs bigint = 10000, @MaxPerDb int = 300;

CREATE TABLE #R (
    DatabaseName sysname, SchemaName sysname, TableName sysname, IndexName sysname, IndexType nvarchar(60), Fill_Factor tinyint, Leaf_Inserts bigint, Leaf_Allocations bigint,
    NonLeaf_Allocations bigint, Page_Latch_Wait_Count bigint, Page_Latch_Wait_Ms bigint, LeadingKeyIsIdentity bit);

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000), @n int;
DECLARE dbc CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases WHERE database_id > 4 AND state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1 ORDER BY name;
OPEN dbc;
FETCH NEXT FROM dbc INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @t = N'
SELECT TOP (@MaxPerDb) DB_NAME() AS d, sc.name AS s, o.name AS t, i.name AS ix, i.type_desc AS ty, i.fill_factor AS ff,
       SUM(os.leaf_insert_count) AS li, SUM(os.leaf_allocation_count) AS la, SUM(os.nonleaf_allocation_count) AS na,
       SUM(os.page_latch_wait_count) AS lc, SUM(os.page_latch_wait_in_ms) AS lm,
       CASE WHEN EXISTS (SELECT 1 FROM sys.index_columns AS ic JOIN sys.columns AS c ON c.object_id = ic.object_id AND c.column_id = ic.column_id
                         WHERE ic.object_id = i.object_id AND ic.index_id = i.index_id AND ic.key_ordinal = 1 AND c.is_identity = 1) THEN 1 ELSE 0 END AS idn
INTO #X
FROM sys.dm_db_index_operational_stats(DB_ID(), NULL, NULL, NULL) AS os
JOIN sys.indexes AS i ON i.object_id = os.object_id AND i.index_id = os.index_id
JOIN sys.objects AS o ON o.object_id = i.object_id AND o.type = ~U~ AND o.is_ms_shipped = 0
JOIN sys.schemas AS sc ON sc.schema_id = o.schema_id
WHERE i.index_id > 0 AND i.type IN (1, 2)
GROUP BY sc.name, o.name, i.name, i.type_desc, i.fill_factor, i.object_id, i.index_id
HAVING SUM(os.leaf_allocation_count) >= @MinAllocations OR SUM(os.page_latch_wait_in_ms) >= @MinLatchMs
ORDER BY SUM(os.leaf_allocation_count) + SUM(os.page_latch_wait_in_ms) DESC;
SELECT @n = @@ROWCOUNT;
INSERT INTO #R SELECT * FROM #X;';
    SET @sql = N'USE ' + QUOTENAME(@db) + N'; ' + REPLACE(@t, N'~', N'''');
    BEGIN TRY
        SET @n = 0;
        EXEC sys.sp_executesql @sql, N'@MinAllocations bigint, @MinLatchMs bigint, @MaxPerDb int, @n int OUTPUT', @MinAllocations = @MinAllocations, @MinLatchMs = @MinLatchMs, @MaxPerDb = @MaxPerDb, @n = @n OUTPUT;
        IF @n >= @MaxPerDb
        BEGIN
            SET @m = N'Database ' + @db + N' has at least ' + CONVERT(nvarchar(20), @MaxPerDb) + N' indexes over the limits; only the worst ' + CONVERT(nvarchar(20), @MaxPerDb) + N' were listed.';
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
       DatabaseName, SchemaName, TableName, IndexName, IndexType, Fill_Factor, Leaf_Inserts, Leaf_Allocations,
       CONVERT(decimal(18,1), 1000.0 * Leaf_Allocations / NULLIF(Leaf_Inserts, 0)) AS Allocations_Per_1000_Inserts,
       NonLeaf_Allocations, Page_Latch_Wait_Count, Page_Latch_Wait_Ms, LeadingKeyIsIdentity,
       CASE WHEN LeadingKeyIsIdentity = 1 AND IndexType = N'CLUSTERED' AND Page_Latch_Wait_Ms >= @MinLatchMs THEN 1 ELSE 0 END AS LastPageHotspotSuspected
INTO #Result
FROM #R
ORDER BY Page_Latch_Wait_Ms + Leaf_Allocations DESC;
SELECT * FROM #Result;
