-- For index reviews: reads against writes, space and table health.
-- Unlike Indexes_To_Drop and Indexes_Hot_Tables, it lists healthy indexes too.
-- Load-controlled, metadata only: it reads partition_stats and index_usage_stats, never the index pages.
--   * only indexes of at least @MinMB (default 10 MB), or any size with 1,000+ writes;
--   * the @MaxPerDb largest per database (default 300); if a database has more, the check finishes as PARTIAL and says so.
-- To change the limits, edit the numbers below.
-- Usage counters restart with the instance, so UptimeDays is returned on every row: read the usage figures with that in mind.
DECLARE @MinMB decimal(18,2) = 10, @MaxPerDb int = 300;

CREATE TABLE #R (
    DatabaseName sysname, SchemaName sysname, TableName sysname, IndexName sysname, IndexType tinyint,
    IsPrimaryKey bit, IsUnique bit, IsUniqueConstraint bit, IsDisabled bit,
    IndexSize_MB decimal(18,2), Total_Rows bigint,
    User_Seeks bigint, User_Scans bigint, User_Lookups bigint, User_Updates bigint, Last_User_Read datetime NULL);

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000), @n int;
DECLARE dbc CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases WHERE database_id > 4 AND state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1 ORDER BY name;
OPEN dbc;
FETCH NEXT FROM dbc INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @t = N'
SELECT @n = COUNT(*) FROM sys.indexes AS i JOIN sys.objects AS o ON o.object_id = i.object_id AND o.type = ~U~
WHERE i.index_id > 0 AND i.is_hypothetical = 0 AND i.name IS NOT NULL;
INSERT INTO #R
SELECT TOP (@MaxPerDb) DB_NAME(), sc.name, o.name, i.name, i.type, i.is_primary_key, i.is_unique, i.is_unique_constraint, i.is_disabled,
       CONVERT(decimal(18,2), p.used_pages * 8.0 / 1024.0), p.row_count,
       COALESCE(u.user_seeks, 0), COALESCE(u.user_scans, 0), COALESCE(u.user_lookups, 0), COALESCE(u.user_updates, 0),
       (SELECT MAX(v) FROM (VALUES (u.last_user_seek), (u.last_user_scan), (u.last_user_lookup)) AS x(v))
FROM sys.indexes AS i
JOIN sys.objects AS o ON o.object_id = i.object_id AND o.type = ~U~ AND o.is_ms_shipped = 0
JOIN sys.schemas AS sc ON sc.schema_id = o.schema_id
JOIN (SELECT object_id, index_id, SUM(used_page_count) AS used_pages, SUM(row_count) AS row_count
      FROM sys.dm_db_partition_stats GROUP BY object_id, index_id) AS p ON p.object_id = i.object_id AND p.index_id = i.index_id
LEFT JOIN sys.dm_db_index_usage_stats AS u ON u.database_id = DB_ID() AND u.object_id = i.object_id AND u.index_id = i.index_id
WHERE i.index_id > 0 AND i.is_hypothetical = 0 AND i.name IS NOT NULL
  AND (p.used_pages * 8.0 / 1024.0 >= @MinMB OR COALESCE(u.user_updates, 0) >= 1000)
ORDER BY p.used_pages DESC;';
    SET @sql = N'USE ' + QUOTENAME(@db) + N'; ' + REPLACE(@t, N'~', N'''');
    BEGIN TRY
        SET @n = 0;
        EXEC sys.sp_executesql @sql, N'@MinMB decimal(18,2), @MaxPerDb int, @n int OUTPUT', @MinMB = @MinMB, @MaxPerDb = @MaxPerDb, @n = @n OUTPUT;
        IF @n > @MaxPerDb
        BEGIN
            SET @m = N'Database ' + @db + N' has ' + CONVERT(nvarchar(20), @n) + N' indexes; only the ' + CONVERT(nvarchar(20), @MaxPerDb)
                   + N' largest were listed.';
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

SELECT @C AS ServerLabel, @@SERVERNAME AS ServerName, GETDATE() AS CaptureDate,
       (SELECT sqlserver_start_time FROM sys.dm_os_sys_info) AS InstanceStart,
       DATEDIFF(DAY, (SELECT sqlserver_start_time FROM sys.dm_os_sys_info), GETDATE()) AS UptimeDays,
       DatabaseName, SchemaName, TableName, IndexName, IndexType, IsPrimaryKey, IsUnique, IsUniqueConstraint, IsDisabled,
       IndexSize_MB, Total_Rows, User_Seeks, User_Scans, User_Lookups,
       User_Seeks + User_Scans + User_Lookups AS User_Reads, User_Updates AS User_Writes, Last_User_Read
FROM #R
ORDER BY IndexSize_MB DESC;
