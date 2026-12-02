-- Nonclustered indexes that take more space than the table's own data (its heap or clustered index): usually a very wide key, a long INCLUDE list,
-- or an index that duplicates most of the table. Each is a candidate for narrowing, not a verdict: a covering index on a narrow table can
-- legitimately be larger than the table's data. KeyColumns / IncludeColumns count the columns so the cause is visible.
-- Load-controlled, metadata only: indexes of at least @MinMB (default 10 MB); the @MaxPerDb largest per database (default 300); if a database has
-- more, the check finishes as PARTIAL and says so. Usage counters restart with the instance.
-- SUMMARY-ROWS: 20
DECLARE @MinMB decimal(18,2) = 10, @MaxPerDb int = 300;

CREATE TABLE #R (
    DatabaseName sysname, SchemaName sysname, TableName sysname, IndexName sysname, IndexSize_MB decimal(18,2), Table_Data_MB decimal(18,2),
    Index_To_Data_Ratio decimal(18,2) NULL, KeyColumns int, IncludeColumns int, User_Reads bigint, User_Writes bigint);

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000), @n int;
DECLARE dbc CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases WHERE database_id > 4 AND state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1 ORDER BY name;
OPEN dbc;
FETCH NEXT FROM dbc INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @t = N'
SELECT TOP (@MaxPerDb) DB_NAME() AS d, sc.name AS s, o.name AS t, i.name AS i,
       CONVERT(decimal(18,2), ip.used_pages * 8.0 / 1024.0) AS imb, CONVERT(decimal(18,2), tp.used_pages * 8.0 / 1024.0) AS tmb,
       CONVERT(decimal(18,2), CASE WHEN tp.used_pages > 0 THEN 1.0 * ip.used_pages / tp.used_pages END) AS ratio,
       (SELECT COUNT(*) FROM sys.index_columns AS ic WHERE ic.object_id = i.object_id AND ic.index_id = i.index_id AND ic.is_included_column = 0) AS kc,
       (SELECT COUNT(*) FROM sys.index_columns AS ic WHERE ic.object_id = i.object_id AND ic.index_id = i.index_id AND ic.is_included_column = 1) AS inc,
       COALESCE(u.user_seeks + u.user_scans + u.user_lookups, 0) AS r, COALESCE(u.user_updates, 0) AS w
INTO #X
FROM sys.indexes AS i
JOIN sys.objects AS o ON o.object_id = i.object_id AND o.type = ~U~ AND o.is_ms_shipped = 0
JOIN sys.schemas AS sc ON sc.schema_id = o.schema_id
CROSS APPLY (SELECT SUM(p.used_page_count) AS used_pages FROM sys.dm_db_partition_stats AS p WHERE p.object_id = i.object_id AND p.index_id = i.index_id) AS ip
CROSS APPLY (SELECT SUM(p.used_page_count) AS used_pages FROM sys.dm_db_partition_stats AS p WHERE p.object_id = i.object_id AND p.index_id < 2) AS tp
LEFT JOIN sys.dm_db_index_usage_stats AS u ON u.database_id = DB_ID() AND u.object_id = i.object_id AND u.index_id = i.index_id
WHERE i.type = 2 AND i.is_hypothetical = 0 AND i.is_disabled = 0 AND i.name IS NOT NULL
  AND ip.used_pages * 8.0 / 1024.0 >= @MinMB AND ip.used_pages > tp.used_pages
ORDER BY ip.used_pages DESC;
SELECT @n = @@ROWCOUNT;
INSERT INTO #R SELECT * FROM #X;';
    SET @sql = N'USE ' + QUOTENAME(@db) + N'; ' + REPLACE(@t, N'~', N'''');
    BEGIN TRY
        SET @n = 0;
        EXEC sys.sp_executesql @sql, N'@MinMB decimal(18,2), @MaxPerDb int, @n int OUTPUT', @MinMB = @MinMB, @MaxPerDb = @MaxPerDb, @n = @n OUTPUT;
        IF @n >= @MaxPerDb
        BEGIN
            SET @m = N'Database ' + @db + N' has at least ' + CONVERT(nvarchar(20), @MaxPerDb) + N' indexes larger than their table; only the ' + CONVERT(nvarchar(20), @MaxPerDb) + N' largest were listed.';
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
       DatabaseName, SchemaName, TableName, IndexName, IndexSize_MB, Table_Data_MB, Index_To_Data_Ratio, KeyColumns, IncludeColumns, User_Reads, User_Writes
INTO #Result
FROM #R
ORDER BY Index_To_Data_Ratio DESC, IndexSize_MB DESC;
SELECT * FROM #Result;
