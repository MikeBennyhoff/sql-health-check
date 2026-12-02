-- DEEPSCAN
-- EST-SECONDS: 180
-- LOAD: Heavy
-- Part of the -DeepScan group.
-- What PAGE compression would save, estimated with sys.sp_estimate_data_compression_savings, for the largest rowstore tables and indexes that are not
-- compressed at all (80 MB or more; the same objects Compression_Opportunity lists, which runs no estimate). The estimate copies a SAMPLE of each
-- object into tempdb and compresses it there, so it is Heavy: tempdb space and I/O, and time on a big table. It changes nothing in the user database.
--   * EstSaving_Pct is a sample-based estimate: treat it as a ranking, and test before applying;
--   * compression costs CPU on every read and write: leave it off a heavily written index until that CPU is measured;
--   * ROW compression is not estimated here (it saves less; run the procedure by hand for it).
-- Only the @TopN (default 10) largest uncompressed objects per database are estimated. Needs a SQL Server edition and version that allow data compression
-- (Enterprise, or Standard from SQL Server 2016 SP1); where it is not allowed the row says so instead of failing the check.
-- SUMMARY-ROWS: 20
DECLARE @MinMB decimal(18,2) = 80, @TopN int = 10;

CREATE TABLE #R (
    DatabaseName sysname, SchemaName sysname, ObjectName sysname, IndexName sysname NULL, IndexId int, Partitions_Estimated int NULL, Current_MB decimal(18,2) NULL,
    EstPage_MB decimal(18,2) NULL, EstSaving_MB decimal(18,2) NULL, EstSaving_Pct decimal(18,2) NULL, Note nvarchar(300) NULL);

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000);
DECLARE dbc CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases WHERE database_id > 4 AND state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1 ORDER BY name;
OPEN dbc;
FETCH NEXT FROM dbc INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @t = N'
SELECT TOP (@TopN) o.object_id AS oid, i.index_id AS iid, sc.name AS s, o.name AS t, i.name AS ix, CONVERT(decimal(18,2), SUM(p.used_page_count) * 8.0 / 1024.0) AS mb
INTO #T
FROM sys.indexes AS i
JOIN sys.objects AS o ON o.object_id = i.object_id AND o.type = ~U~ AND o.is_ms_shipped = 0
JOIN sys.schemas AS sc ON sc.schema_id = o.schema_id
JOIN sys.partitions AS pt ON pt.object_id = i.object_id AND pt.index_id = i.index_id
JOIN sys.dm_db_partition_stats AS p ON p.partition_id = pt.partition_id
WHERE i.type IN (0, 1, 2) AND i.is_disabled = 0
GROUP BY o.object_id, i.index_id, sc.name, o.name, i.name
HAVING MAX(pt.data_compression) = 0 AND SUM(p.used_page_count) * 8.0 / 1024.0 >= @MinMB
ORDER BY SUM(p.used_page_count) DESC;
DECLARE @oid int, @iid int, @s sysname, @o sysname, @ix sysname, @mb decimal(18,2);
DECLARE ec CURSOR LOCAL FAST_FORWARD FOR SELECT oid, iid, s, t, ix, mb FROM #T ORDER BY mb DESC;
OPEN ec;
FETCH NEXT FROM ec INTO @oid, @iid, @s, @o, @ix, @mb;
WHILE @@FETCH_STATUS = 0
BEGIN
    CREATE TABLE #E (object_name sysname, schema_name sysname, index_id int, partition_number int, cur_kb bigint, req_kb bigint, samp_cur_kb bigint, samp_req_kb bigint);
    BEGIN TRY
        INSERT INTO #E EXEC sys.sp_estimate_data_compression_savings @schema_name = @s, @object_name = @o, @index_id = @iid, @partition_number = NULL, @data_compression = N~PAGE~;
        INSERT INTO #R
        SELECT DB_NAME(), @s, @o, @ix, @iid, COUNT(*), CONVERT(decimal(18,2), SUM(cur_kb) / 1024.0), CONVERT(decimal(18,2), SUM(req_kb) / 1024.0),
               CONVERT(decimal(18,2), (SUM(cur_kb) - SUM(req_kb)) / 1024.0), CONVERT(decimal(18,2), 100.0 * (SUM(cur_kb) - SUM(req_kb)) / NULLIF(SUM(cur_kb), 0)), NULL
        FROM #E;
    END TRY
    BEGIN CATCH
        INSERT INTO #R VALUES (DB_NAME(), @s, @o, @ix, @iid, NULL, @mb, NULL, NULL, NULL, LEFT(ERROR_MESSAGE(), 300));
    END CATCH
    DROP TABLE #E;
    FETCH NEXT FROM ec INTO @oid, @iid, @s, @o, @ix, @mb;
END
CLOSE ec; DEALLOCATE ec;';
    SET @sql = N'USE ' + QUOTENAME(@db) + N'; ' + REPLACE(@t, N'~', N'''');
    BEGIN TRY
        EXEC sys.sp_executesql @sql, N'@MinMB decimal(18,2), @TopN int', @MinMB = @MinMB, @TopN = @TopN;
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
       DatabaseName, SchemaName, ObjectName, IndexName, IndexId, Partitions_Estimated, Current_MB, EstPage_MB, EstSaving_MB, EstSaving_Pct, Note
INTO #Result
FROM #R
ORDER BY EstSaving_MB DESC;
SELECT * FROM #Result;
