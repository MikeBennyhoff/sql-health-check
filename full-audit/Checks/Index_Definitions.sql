-- The exact definition of every nonclustered rowstore index, in pieces that can be turned into a faithful CREATE INDEX statement: quoted key columns with
-- ASC/DESC, quoted include columns, filter, fill factor, pad index, ignore-duplicate-key, row/page-lock settings, statistics-recompute setting, data
-- compression, and where the index is stored (a filegroup, or a partition scheme and its partition column). Without it a disabled index could be restored
-- (a REBUILD keeps the definition) but a DROPPED one could not be recreated, and a merge could not widen an index. Tools\New-IndexFixScripts.py reads it;
-- nothing here changes anything.
-- Compression = MIXED means the partitions differ and the index is NOT scripted (a single statement cannot restore it). Primary keys, unique constraints and
-- clustered indexes are left out on purpose: they are never disabled or dropped by the generated scripts. Disabled indexes are included (IsDisabled).
-- Load-controlled, metadata only: indexes of tables of at least @MinRows rows (default 1,000), @MaxPerDb largest per database (default 3,000); if a
-- database has more, the check finishes as PARTIAL and says so (an index not listed here is never scripted for DROP or merge).
-- SUMMARY-ROWS: 5
DECLARE @MinRows bigint = 1000, @MaxPerDb int = 3000;

CREATE TABLE #R (
    DatabaseName sysname, SchemaName sysname, TableName sysname, IndexName sysname, IsUnique bit, IsDisabled bit, KeyColumnsSql nvarchar(max) NULL, IncludeColumnsSql nvarchar(max) NULL,
    FilterDefinition nvarchar(max) NULL, Fill_Factor tinyint, PadIndex bit, IgnoreDupKey bit, AllowRowLocks bit, AllowPageLocks bit, StatsNoRecompute bit NULL,
    Compression nvarchar(60) NULL, DataSpaceName sysname NULL, DataSpaceIsPartitionScheme bit, PartitionColumn sysname NULL, IndexSize_MB decimal(18,2) NULL);

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000), @n int;
DECLARE dbc CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases WHERE database_id > 4 AND state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1 ORDER BY name;
OPEN dbc;
FETCH NEXT FROM dbc INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @t = N'
SELECT TOP (@MaxPerDb) DB_NAME() AS d, sc.name AS s, o.name AS t, i.name AS ix, i.is_unique AS iu, i.is_disabled AS idis,
  STUFF((SELECT N~, ~ + QUOTENAME(c.name) + CASE WHEN ic.is_descending_key = 1 THEN N~ DESC~ ELSE N~ ASC~ END
         FROM sys.index_columns AS ic JOIN sys.columns AS c ON c.object_id = ic.object_id AND c.column_id = ic.column_id
         WHERE ic.object_id = i.object_id AND ic.index_id = i.index_id AND ic.is_included_column = 0 AND ic.key_ordinal > 0
         ORDER BY ic.key_ordinal FOR XML PATH(~~), TYPE).value(~.~, ~nvarchar(max)~), 1, 2, N~~) AS kc,
  STUFF((SELECT N~, ~ + QUOTENAME(c.name)
         FROM sys.index_columns AS ic JOIN sys.columns AS c ON c.object_id = ic.object_id AND c.column_id = ic.column_id
         WHERE ic.object_id = i.object_id AND ic.index_id = i.index_id AND ic.is_included_column = 1
         ORDER BY ic.index_column_id FOR XML PATH(~~), TYPE).value(~.~, ~nvarchar(max)~), 1, 2, N~~) AS inc,
  i.filter_definition AS fd, i.fill_factor AS ff, i.is_padded AS pad, i.ignore_dup_key AS idk, i.allow_row_locks AS arl, i.allow_page_locks AS apl,
  (SELECT TOP (1) st.no_recompute FROM sys.stats AS st WHERE st.object_id = i.object_id AND st.stats_id = i.index_id) AS snr,
  CASE WHEN (SELECT COUNT(DISTINCT p2.data_compression_desc) FROM sys.partitions AS p2 WHERE p2.object_id = i.object_id AND p2.index_id = i.index_id) > 1 THEN N~MIXED~
       ELSE (SELECT MAX(p2.data_compression_desc) FROM sys.partitions AS p2 WHERE p2.object_id = i.object_id AND p2.index_id = i.index_id) END AS cmp,
  ds.name AS dsn, CASE WHEN ds.type = N~PS~ THEN 1 ELSE 0 END AS dsps,
  (SELECT TOP (1) c.name FROM sys.index_columns AS ic JOIN sys.columns AS c ON c.object_id = ic.object_id AND c.column_id = ic.column_id
   WHERE ic.object_id = i.object_id AND ic.index_id = i.index_id AND ic.partition_ordinal = 1) AS pcol,
  CONVERT(decimal(18,2), (SELECT SUM(p.used_page_count) FROM sys.dm_db_partition_stats AS p WHERE p.object_id = i.object_id AND p.index_id = i.index_id) * 8.0 / 1024.0) AS mb
INTO #X
FROM sys.indexes AS i
JOIN sys.objects AS o ON o.object_id = i.object_id AND o.type = ~U~ AND o.is_ms_shipped = 0
JOIN sys.schemas AS sc ON sc.schema_id = o.schema_id
JOIN sys.data_spaces AS ds ON ds.data_space_id = i.data_space_id
CROSS APPLY (SELECT SUM(x.row_count) AS r FROM sys.dm_db_partition_stats AS x WHERE x.object_id = o.object_id AND x.index_id < 2) AS tr
WHERE i.type = 2 AND i.is_hypothetical = 0 AND i.is_primary_key = 0 AND i.is_unique_constraint = 0 AND i.name IS NOT NULL AND tr.r >= @MinRows
ORDER BY (SELECT SUM(p.used_page_count) FROM sys.dm_db_partition_stats AS p WHERE p.object_id = i.object_id AND p.index_id = i.index_id) DESC;
SELECT @n = @@ROWCOUNT;
INSERT INTO #R SELECT * FROM #X;';
    SET @sql = N'USE ' + QUOTENAME(@db) + N'; ' + REPLACE(@t, N'~', N'''');
    BEGIN TRY
        SET @n = 0;
        EXEC sys.sp_executesql @sql, N'@MinRows bigint, @MaxPerDb int, @n int OUTPUT', @MinRows = @MinRows, @MaxPerDb = @MaxPerDb, @n = @n OUTPUT;
        IF @n >= @MaxPerDb
        BEGIN
            SET @m = N'Database ' + @db + N' has at least ' + CONVERT(nvarchar(20), @MaxPerDb) + N' nonclustered indexes; only the ' + CONVERT(nvarchar(20), @MaxPerDb) + N' largest definitions were captured.';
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
       DatabaseName, SchemaName, TableName, IndexName, IsUnique, IsDisabled, KeyColumnsSql, IncludeColumnsSql, FilterDefinition, Fill_Factor, PadIndex, IgnoreDupKey,
       AllowRowLocks, AllowPageLocks, StatsNoRecompute, Compression, DataSpaceName, DataSpaceIsPartitionScheme, PartitionColumn, IndexSize_MB
INTO #Result
FROM #R
ORDER BY DatabaseName, SchemaName, TableName, IndexName;
SELECT * FROM #Result;
