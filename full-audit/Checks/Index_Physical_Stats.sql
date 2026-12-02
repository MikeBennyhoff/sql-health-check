-- DEEPSCAN
-- EST-SECONDS: 120
-- LOAD: Heavy
-- Part of the -DeepScan group.
-- Page-level fragmentation and page density from sys.dm_db_index_physical_stats, in SAMPLED mode (reads about 1% of the pages of an index of 10,000 or
-- more pages, all of a smaller one). Index_Frag only covers indexes of 10,000+ pages and skips heaps; this adds, per index (all partitions combined):
--   * AvgFragmentation_Pct: logical fragmentation (pages out of order), weighted by pages. Over 30 percent on a large index read in ranges can matter;
--     on SSD or a busy SAN the effect is usually small, so do not rebuild on this number alone;
--   * AvgPageSpaceUsed_Pct: page density. Well under 70 percent wastes space and memory and is a better reason to rebuild than fragmentation;
--   * ForwardedRecords (heaps): rows that moved and left a pointer behind, each costing an extra read; a high count is a reason to rebuild the heap;
--   * GhostRecords: deleted rows not yet cleaned up.
-- Heavy: it reads the index pages (I/O) of the @MaxPerDb largest indexes of at least @MinPages pages (default 1,000 pages, 500 indexes per database).
-- Run it in a quiet window; set @Mode to LIMITED to ease it (no page density, no forwarded-record count) or DETAILED for a full scan (very slow).
-- If a database has more indexes than @MaxPerDb the check finishes as PARTIAL and says so. Skipped: columnstore, XML and spatial indexes.
-- SUMMARY-ROWS: 20
DECLARE @MinPages bigint = 1000, @MaxPerDb int = 500, @Mode nvarchar(20) = N'SAMPLED';

CREATE TABLE #R (
    DatabaseName sysname, SchemaName sysname, TableName sysname, IndexName sysname, IndexType nvarchar(60), Pages bigint, Size_MB decimal(18,2),
    AvgFragmentation_Pct decimal(18,2) NULL, AvgPageSpaceUsed_Pct decimal(18,2) NULL, Fragments bigint, ForwardedRecords bigint NULL, GhostRecords bigint NULL, Mode nvarchar(20));

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000), @n int;
DECLARE dbc CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases WHERE database_id > 4 AND state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1 ORDER BY name;
OPEN dbc;
FETCH NEXT FROM dbc INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @t = N'
SELECT @n = COUNT(*) FROM sys.indexes AS i JOIN sys.objects AS o ON o.object_id = i.object_id AND o.type = ~U~ WHERE i.type IN (0, 1, 2);
SELECT TOP (@MaxPerDb) i.object_id AS oid, i.index_id AS iid, sc.name AS s, o.name AS t, COALESCE(i.name, N~(heap)~) AS ix, i.type_desc AS ty
INTO #L
FROM sys.indexes AS i
JOIN sys.objects AS o ON o.object_id = i.object_id AND o.type = ~U~ AND o.is_ms_shipped = 0
JOIN sys.schemas AS sc ON sc.schema_id = o.schema_id
JOIN (SELECT object_id, index_id, SUM(used_page_count) AS used_pages FROM sys.dm_db_partition_stats GROUP BY object_id, index_id) AS p
     ON p.object_id = i.object_id AND p.index_id = i.index_id
WHERE i.type IN (0, 1, 2) AND i.is_disabled = 0 AND p.used_pages >= @MinPages
ORDER BY p.used_pages DESC;
INSERT INTO #R
SELECT DB_NAME(), l.s, l.t, l.ix, l.ty, SUM(ps.page_count), CONVERT(decimal(18,2), SUM(ps.page_count) * 8.0 / 1024.0),
       CONVERT(decimal(18,2), SUM(ps.avg_fragmentation_in_percent * ps.page_count) / NULLIF(SUM(ps.page_count), 0)),
       CONVERT(decimal(18,2), SUM(ps.avg_page_space_used_in_percent * ps.page_count) / NULLIF(SUM(ps.page_count), 0)),
       SUM(ps.fragment_count), SUM(ps.forwarded_record_count), SUM(ps.ghost_record_count), @Mode
FROM #L AS l
CROSS APPLY sys.dm_db_index_physical_stats(DB_ID(), l.oid, l.iid, NULL, @Mode) AS ps
WHERE ps.alloc_unit_type_desc = N~IN_ROW_DATA~
GROUP BY l.s, l.t, l.ix, l.ty;';
    SET @sql = N'USE ' + QUOTENAME(@db) + N'; ' + REPLACE(@t, N'~', N'''');
    BEGIN TRY
        SET @n = 0;
        EXEC sys.sp_executesql @sql, N'@MinPages bigint, @MaxPerDb int, @Mode nvarchar(20), @n int OUTPUT', @MinPages = @MinPages, @MaxPerDb = @MaxPerDb, @Mode = @Mode, @n = @n OUTPUT;
        IF @n > @MaxPerDb
        BEGIN
            SET @m = N'Database ' + @db + N' has ' + CONVERT(nvarchar(20), @n) + N' rowstore indexes; only the ' + CONVERT(nvarchar(20), @MaxPerDb) + N' largest (of at least ' + CONVERT(nvarchar(20), @MinPages) + N' pages) were scanned.';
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
       DatabaseName, SchemaName, TableName, IndexName, IndexType, Pages, Size_MB, AvgFragmentation_Pct, AvgPageSpaceUsed_Pct, Fragments, ForwardedRecords, GhostRecords, Mode
INTO #Result
FROM #R
ORDER BY Size_MB DESC;
SELECT * FROM #Result;
