-- DEEPSCAN
-- EST-SECONDS: 45
-- LOAD: Medium
-- Part of the -DeepScan group.
-- Statistics detail PER TABLE. Stats_Snapshot1 gives only counts per database; this lists the tables where statistics are most likely hurting plans:
-- how many statistics the table has, the oldest and newest update, the largest number of row changes since an update (and as a percent of the rows),
-- the smallest sample rate (a low sample on a skewed column gives poor estimates), and how many statistics have automatic updating switched off
-- (NoRecomputeCount). Stale statistics are a more common cause of "an index is not used" than a bad index: update them before judging an index.
-- Reads sys.dm_db_stats_properties for every statistic of the tables listed (SQL Server 2008 R2 SP2 / 2012 SP1 or later), which can be slow on a
-- server with very many statistics. Tables of at least @MinRows rows (default 100,000); the @MaxPerDb with the most row changes per database
-- (default 500); if a database has more, the check finishes as PARTIAL and says so. Counters restart only when a statistic is updated or rebuilt.
-- SUMMARY-ROWS: 20
DECLARE @MinRows bigint = 100000, @MaxPerDb int = 500;

CREATE TABLE #R (
    DatabaseName sysname, SchemaName sysname, TableName sysname, Table_Rows bigint, StatsCount int, OldestUpdate datetime NULL, NewestUpdate datetime NULL,
    Max_Row_Changes bigint, Max_Pct_Modified decimal(18,2) NULL, Min_Sample_Pct decimal(18,2) NULL, NoRecomputeCount int);

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000), @n int;
DECLARE dbc CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases WHERE database_id > 4 AND state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1 ORDER BY name;
OPEN dbc;
FETCH NEXT FROM dbc INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @t = N'
SELECT TOP (@MaxPerDb) DB_NAME() AS d, sc.name AS s, o.name AS t, MAX(tr.r) AS r, COUNT(*) AS sn, MIN(sp.last_updated) AS oldu, MAX(sp.last_updated) AS newu,
       MAX(sp.modification_counter) AS mc, CONVERT(decimal(18,2), MAX(100.0 * sp.modification_counter / NULLIF(sp.rows, 0))) AS pm,
       CONVERT(decimal(18,2), MIN(100.0 * sp.rows_sampled / NULLIF(sp.rows, 0))) AS sm, SUM(CONVERT(int, st.no_recompute)) AS nr
INTO #X
FROM sys.objects AS o
JOIN sys.schemas AS sc ON sc.schema_id = o.schema_id
CROSS APPLY (SELECT SUM(p.row_count) AS r FROM sys.dm_db_partition_stats AS p WHERE p.object_id = o.object_id AND p.index_id < 2) AS tr
JOIN sys.stats AS st ON st.object_id = o.object_id
CROSS APPLY sys.dm_db_stats_properties(st.object_id, st.stats_id) AS sp
WHERE o.type = ~U~ AND o.is_ms_shipped = 0 AND tr.r >= @MinRows
GROUP BY sc.name, o.name
ORDER BY MAX(sp.modification_counter) DESC;
SELECT @n = @@ROWCOUNT;
INSERT INTO #R SELECT * FROM #X;';
    SET @sql = N'USE ' + QUOTENAME(@db) + N'; ' + REPLACE(@t, N'~', N'''');
    BEGIN TRY
        SET @n = 0;
        EXEC sys.sp_executesql @sql, N'@MinRows bigint, @MaxPerDb int, @n int OUTPUT', @MinRows = @MinRows, @MaxPerDb = @MaxPerDb, @n = @n OUTPUT;
        IF @n >= @MaxPerDb
        BEGIN
            SET @m = N'Database ' + @db + N' has at least ' + CONVERT(nvarchar(20), @MaxPerDb) + N' large tables; only the ' + CONVERT(nvarchar(20), @MaxPerDb) + N' with the most row changes were listed.';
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
       DatabaseName, SchemaName, TableName, Table_Rows, StatsCount, OldestUpdate, NewestUpdate, DATEDIFF(DAY, OldestUpdate, GETDATE()) AS OldestUpdate_DaysAgo,
       Max_Row_Changes, Max_Pct_Modified, Min_Sample_Pct, NoRecomputeCount
INTO #Result
FROM #R
ORDER BY Max_Row_Changes DESC;
SELECT * FROM #Result;
