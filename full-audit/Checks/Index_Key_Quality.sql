-- DEEPSCAN
-- EST-SECONDS: 60
-- LOAD: Medium
-- Part of the -DeepScan group.
-- Is the FIRST key column of an index selective enough to be worth leading with? For the @TopN largest indexes of each database (tables of at least
-- @MinRows rows), the density vector of the index's statistics is read (DBCC SHOW_STATISTICS ... WITH DENSITY_VECTOR: it reads the statistic, not the
-- table) and turned into an estimated number of DISTINCT values of the leading column and what share of the rows that is:
--   * "Low-selectivity leading column": fewer than @LowDistinct (default 100) distinct values on a table of 100,000+ rows (a status flag, a bit, a
--     company or branch code): a query on that column alone gets little from the index, and as the lead of a wider index it only helps if the next
--     columns are filtered too. Often right on purpose (partition-like columns); a place to look, not a verdict;
--   * "Unique index on a nullable column": allows exactly one NULL, which is rarely the intent.
-- The estimate is only as good as the statistic: Stats_Table_Detail / Stats_Index_Detail show whether it is stale. An index with no statistic is skipped.
-- Medium: one small DBCC read per index; the @TopN (default 50) largest per database.
-- SUMMARY-ROWS: 20
DECLARE @MinRows bigint = 100000, @TopN int = 50, @LowDistinct int = 100;

CREATE TABLE #R (
    DatabaseName sysname, SchemaName sysname, TableName sysname, IndexName sysname, IsUnique bit, Table_Rows bigint, LeadingColumn sysname NULL, LeadingType sysname NULL,
    LeadingNullable bit NULL, Est_Distinct_Values bigint NULL, Distinct_Pct_Of_Rows decimal(18,4) NULL, IndexSize_MB decimal(18,2) NULL, Finding nvarchar(120) NULL);

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000);
DECLARE dbc CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases WHERE database_id > 4 AND state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1 ORDER BY name;
OPEN dbc;
FETCH NEXT FROM dbc INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @t = N'
SELECT TOP (@TopN) sc.name AS s, o.name AS t, i.name AS ix, i.is_unique AS iu, tr.r AS r, c.name AS lc, ty.name AS lt, c.is_nullable AS ln,
       CONVERT(decimal(18,2), p.used_pages * 8.0 / 1024.0) AS mb
INTO #L
FROM sys.indexes AS i
JOIN sys.objects AS o ON o.object_id = i.object_id AND o.type = ~U~ AND o.is_ms_shipped = 0
JOIN sys.schemas AS sc ON sc.schema_id = o.schema_id
CROSS APPLY (SELECT SUM(x.row_count) AS r FROM sys.dm_db_partition_stats AS x WHERE x.object_id = o.object_id AND x.index_id < 2) AS tr
JOIN (SELECT object_id, index_id, SUM(used_page_count) AS used_pages FROM sys.dm_db_partition_stats GROUP BY object_id, index_id) AS p ON p.object_id = i.object_id AND p.index_id = i.index_id
JOIN sys.index_columns AS ic ON ic.object_id = i.object_id AND ic.index_id = i.index_id AND ic.key_ordinal = 1
JOIN sys.columns AS c ON c.object_id = ic.object_id AND c.column_id = ic.column_id
JOIN sys.types AS ty ON ty.user_type_id = c.user_type_id
WHERE i.index_id > 0 AND i.type IN (1, 2) AND i.is_disabled = 0 AND i.is_hypothetical = 0 AND i.name IS NOT NULL AND tr.r >= @MinRows
ORDER BY p.used_pages DESC;
DECLARE @s sysname, @o sysname, @ix sysname, @iu bit, @r bigint, @lc sysname, @lt sysname, @ln bit, @mb decimal(18,2), @dens float, @cmd nvarchar(max);
DECLARE ec CURSOR LOCAL FAST_FORWARD FOR SELECT s, t, ix, iu, r, lc, lt, ln, mb FROM #L ORDER BY mb DESC;
OPEN ec;
FETCH NEXT FROM ec INTO @s, @o, @ix, @iu, @r, @lc, @lt, @ln, @mb;
WHILE @@FETCH_STATUS = 0
BEGIN
    CREATE TABLE #D (all_density float, avg_length float, cols nvarchar(4000));
    SET @dens = NULL;
    BEGIN TRY
        SET @cmd = N~DBCC SHOW_STATISTICS (~~~ + REPLACE(QUOTENAME(@s) + N~.~ + QUOTENAME(@o), N~~~~, N~~~~~~) + N~~~, ~~~ + REPLACE(@ix, N~~~~, N~~~~~~) + N~~~) WITH DENSITY_VECTOR, NO_INFOMSGS~;
        INSERT INTO #D EXEC (@cmd);
        SELECT TOP (1) @dens = all_density FROM #D WHERE LTRIM(RTRIM(cols)) = @lc;
    END TRY
    BEGIN CATCH
        SET @dens = NULL;
    END CATCH
    INSERT INTO #R
    SELECT DB_NAME(), @s, @o, @ix, @iu, @r, @lc, @lt, @ln,
           CASE WHEN @dens > 0 THEN CONVERT(bigint, 1.0 / @dens) END,
           CASE WHEN @dens > 0 AND @r > 0 THEN CONVERT(decimal(18,4), 100.0 * (1.0 / @dens) / @r) END, @mb,
           CASE WHEN @dens > 0 AND 1.0 / @dens < @LowDistinct THEN N~Low-selectivity leading column~
                WHEN @iu = 1 AND @ln = 1 THEN N~Unique index on a nullable column~ END;
    DROP TABLE #D;
    FETCH NEXT FROM ec INTO @s, @o, @ix, @iu, @r, @lc, @lt, @ln, @mb;
END
CLOSE ec; DEALLOCATE ec;';
    SET @sql = N'USE ' + QUOTENAME(@db) + N'; ' + REPLACE(@t, N'~', N'''');
    BEGIN TRY
        EXEC sys.sp_executesql @sql, N'@MinRows bigint, @TopN int, @LowDistinct int', @MinRows = @MinRows, @TopN = @TopN, @LowDistinct = @LowDistinct;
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
       DatabaseName, SchemaName, TableName, IndexName, IsUnique, Table_Rows, LeadingColumn, LeadingType, LeadingNullable, Est_Distinct_Values, Distinct_Pct_Of_Rows, IndexSize_MB, Finding
INTO #Result
FROM #R
ORDER BY CASE WHEN Finding IS NULL THEN 1 ELSE 0 END, IndexSize_MB DESC;
SELECT * FROM #Result;
