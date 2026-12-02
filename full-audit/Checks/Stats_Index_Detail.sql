-- DEEPSCAN
-- EST-SECONDS: 45
-- LOAD: Medium
-- Part of the -DeepScan group.
-- The statistics that belong to INDEXES, one row per index (Stats_Table_Detail is per table): when each was last updated, how many rows changed since,
-- the sample rate, whether automatic updating is off (NoRecompute), whether the statistic is incremental or filtered, and an ASCENDING-KEY flag.
--   * AscendingKeyRisk = 1: the index leads with a date/time column or an IDENTITY column and rows have changed since the last update. New rows then lie
--     BEYOND the last value the histogram knows, so the optimizer estimates close to one row for the newest data, which is the data most queries ask for:
--     a bad plan the index cannot fix. The fix is a statistics update (more often than the automatic threshold allows), not a new index.
--     It is a flag from the shape of the index and the change count only; the table itself is not queried to see how far the newest value is past the histogram.
-- Reads sys.dm_db_stats_properties for each index listed (SQL Server 2008 R2 SP2 / 2012 SP1 or later). Indexes of tables of at least @MinRows rows
-- (default 100,000); the @MaxPerDb with the most row changes per database (default 500); if a database has more, the check finishes as PARTIAL.
-- SUMMARY-ROWS: 20
DECLARE @MinRows bigint = 100000, @MaxPerDb int = 500;

CREATE TABLE #R (
    DatabaseName sysname, SchemaName sysname, TableName sysname, IndexName sysname, LeadingColumn sysname NULL, LeadingType sysname NULL, Table_Rows bigint,
    Last_Updated datetime NULL, Days_Since_Update int NULL, Row_Changes bigint, Pct_Modified decimal(18,2) NULL, Sample_Pct decimal(18,2) NULL, HistogramSteps int NULL,
    NoRecompute bit, HasFilter bit, IsIncremental bit NULL, AscendingKeyRisk bit);

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000), @n int;
DECLARE dbc CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases WHERE database_id > 4 AND state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1 ORDER BY name;
OPEN dbc;
FETCH NEXT FROM dbc INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @t = N'
SELECT TOP (@MaxPerDb) DB_NAME() AS d, sc.name AS s, o.name AS t, i.name AS ix, c.name AS lc, ty.name AS lt, tr.r AS r,
       sp.last_updated AS lu, DATEDIFF(DAY, sp.last_updated, GETDATE()) AS ds, sp.modification_counter AS mc,
       CONVERT(decimal(18,2), 100.0 * sp.modification_counter / NULLIF(sp.rows, 0)) AS pm, CONVERT(decimal(18,2), 100.0 * sp.rows_sampled / NULLIF(sp.rows, 0)) AS sm,
       sp.steps AS stp, st.no_recompute AS nr, st.has_filter AS hf, CONVERT(bit, NULL) AS inc,
       CONVERT(bit, CASE WHEN (ty.name IN (N~date~, N~datetime~, N~datetime2~, N~smalldatetime~, N~datetimeoffset~) OR c.is_identity = 1) AND sp.modification_counter > 0 THEN 1 ELSE 0 END) AS asc_risk,
       i.object_id AS oid, i.index_id AS iid
INTO #X
FROM sys.indexes AS i
JOIN sys.objects AS o ON o.object_id = i.object_id AND o.type = ~U~ AND o.is_ms_shipped = 0
JOIN sys.schemas AS sc ON sc.schema_id = o.schema_id
CROSS APPLY (SELECT SUM(x.row_count) AS r FROM sys.dm_db_partition_stats AS x WHERE x.object_id = o.object_id AND x.index_id < 2) AS tr
JOIN sys.stats AS st ON st.object_id = i.object_id AND st.stats_id = i.index_id
CROSS APPLY sys.dm_db_stats_properties(st.object_id, st.stats_id) AS sp
LEFT JOIN sys.index_columns AS ic ON ic.object_id = i.object_id AND ic.index_id = i.index_id AND ic.key_ordinal = 1
LEFT JOIN sys.columns AS c ON c.object_id = ic.object_id AND c.column_id = ic.column_id
LEFT JOIN sys.types AS ty ON ty.user_type_id = c.user_type_id
WHERE i.index_id > 0 AND i.type IN (1, 2) AND i.is_hypothetical = 0 AND i.name IS NOT NULL AND tr.r >= @MinRows
ORDER BY sp.modification_counter DESC;
SELECT @n = @@ROWCOUNT;
IF COL_LENGTH(N~sys.stats~, N~is_incremental~) IS NOT NULL
    EXEC (N~UPDATE x SET inc = s.is_incremental FROM #X AS x JOIN sys.stats AS s ON s.object_id = x.oid AND s.stats_id = x.iid~);
INSERT INTO #R SELECT d, s, t, ix, lc, lt, r, lu, ds, mc, pm, sm, stp, nr, hf, inc, asc_risk FROM #X;';
    SET @sql = N'USE ' + QUOTENAME(@db) + N'; ' + REPLACE(@t, N'~', N'''');
    BEGIN TRY
        SET @n = 0;
        EXEC sys.sp_executesql @sql, N'@MinRows bigint, @MaxPerDb int, @n int OUTPUT', @MinRows = @MinRows, @MaxPerDb = @MaxPerDb, @n = @n OUTPUT;
        IF @n >= @MaxPerDb
        BEGIN
            SET @m = N'Database ' + @db + N' has at least ' + CONVERT(nvarchar(20), @MaxPerDb) + N' large indexes; only the ' + CONVERT(nvarchar(20), @MaxPerDb) + N' with the most row changes were listed.';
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
       DatabaseName, SchemaName, TableName, IndexName, LeadingColumn, LeadingType, Table_Rows, Last_Updated, Days_Since_Update, Row_Changes, Pct_Modified, Sample_Pct, HistogramSteps,
       NoRecompute, HasFilter, IsIncremental, AscendingKeyRisk
INTO #Result
FROM #R
ORDER BY AscendingKeyRisk DESC, Row_Changes DESC;
SELECT * FROM #Result;
