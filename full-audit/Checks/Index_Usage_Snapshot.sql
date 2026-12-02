-- DEEPSCAN
-- EST-SECONDS: 30
-- LOAD: Medium
-- Part of the -DeepScan group.
-- A re-runnable SNAPSHOT of every index's usage, built to be compared with a later run: reads, writes and row-level modifications per index, with
-- InstanceStart on every row. Usage counters restart with the instance, so one run only shows "since the last restart"; two runs a week or a month
-- apart (kept in their own Output folders on your PC; nothing is written to the server) show what each index did IN BETWEEN, which is
-- what a month-end needs. Compare the two CSV files; a restart in between (a later InstanceStart) starts the counters again from zero.
-- Load-controlled, metadata only: every index of a table of at least @MinRows rows (default 1,000), @MaxPerDb largest per database (default 3,000);
-- if a database has more, the check finishes as PARTIAL and says so.
-- SUMMARY-ROWS: 10
DECLARE @MinRows bigint = 1000, @MaxPerDb int = 3000;

CREATE TABLE #R (
    DatabaseName sysname, SchemaName sysname, TableName sysname, IndexName sysname, IndexType nvarchar(60), IsUnique bit, IsPrimaryKey bit, IsDisabled bit,
    IndexSize_MB decimal(18,2) NULL, Total_Rows bigint, User_Seeks bigint, User_Scans bigint, User_Lookups bigint, User_Updates bigint,
    Leaf_Inserts bigint, Leaf_Updates bigint, Leaf_Deletes bigint, Last_User_Read datetime NULL, Last_User_Update datetime NULL);

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000), @n int;
DECLARE dbc CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases WHERE database_id > 4 AND state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1 ORDER BY name;
OPEN dbc;
FETCH NEXT FROM dbc INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @t = N'
SELECT TOP (@MaxPerDb) DB_NAME() AS d, sc.name AS s, o.name AS t, COALESCE(i.name, N~(heap)~) AS ix, i.type_desc AS ty, i.is_unique AS iu, i.is_primary_key AS ip, i.is_disabled AS id,
       CONVERT(decimal(18,2), p.used_pages * 8.0 / 1024.0) AS mb, p.row_count AS rc,
       COALESCE(u.user_seeks, 0) AS sk, COALESCE(u.user_scans, 0) AS sn, COALESCE(u.user_lookups, 0) AS lk, COALESCE(u.user_updates, 0) AS up,
       COALESCE(os.ins, 0) AS li, COALESCE(os.upd, 0) AS lu, COALESCE(os.del, 0) AS ld,
       (SELECT MAX(v) FROM (VALUES (u.last_user_seek), (u.last_user_scan), (u.last_user_lookup)) AS x(v)) AS lr, u.last_user_update AS lupd
INTO #X
FROM sys.indexes AS i
JOIN sys.objects AS o ON o.object_id = i.object_id AND o.type = ~U~ AND o.is_ms_shipped = 0
JOIN sys.schemas AS sc ON sc.schema_id = o.schema_id
JOIN (SELECT object_id, index_id, SUM(used_page_count) AS used_pages, SUM(row_count) AS row_count FROM sys.dm_db_partition_stats GROUP BY object_id, index_id) AS p
     ON p.object_id = i.object_id AND p.index_id = i.index_id
CROSS APPLY (SELECT SUM(x.row_count) AS r FROM sys.dm_db_partition_stats AS x WHERE x.object_id = o.object_id AND x.index_id < 2) AS tr
LEFT JOIN sys.dm_db_index_usage_stats AS u ON u.database_id = DB_ID() AND u.object_id = i.object_id AND u.index_id = i.index_id
OUTER APPLY (SELECT SUM(s.leaf_insert_count) AS ins, SUM(s.leaf_update_count) AS upd, SUM(s.leaf_delete_count) AS del
             FROM sys.dm_db_index_operational_stats(DB_ID(), i.object_id, i.index_id, NULL) AS s) AS os
WHERE i.is_hypothetical = 0 AND i.type IN (0, 1, 2) AND tr.r >= @MinRows
ORDER BY p.used_pages DESC;
SELECT @n = @@ROWCOUNT;
INSERT INTO #R SELECT * FROM #X;';
    SET @sql = N'USE ' + QUOTENAME(@db) + N'; ' + REPLACE(@t, N'~', N'''');
    BEGIN TRY
        SET @n = 0;
        EXEC sys.sp_executesql @sql, N'@MinRows bigint, @MaxPerDb int, @n int OUTPUT', @MinRows = @MinRows, @MaxPerDb = @MaxPerDb, @n = @n OUTPUT;
        IF @n >= @MaxPerDb
        BEGIN
            SET @m = N'Database ' + @db + N' has at least ' + CONVERT(nvarchar(20), @MaxPerDb) + N' indexes; only the ' + CONVERT(nvarchar(20), @MaxPerDb) + N' largest were snapshotted.';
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
       (SELECT sqlserver_start_time FROM sys.dm_os_sys_info) AS InstanceStart,
       DatabaseName, SchemaName, TableName, IndexName, IndexType, IsUnique, IsPrimaryKey, IsDisabled, IndexSize_MB, Total_Rows,
       User_Seeks, User_Scans, User_Lookups, User_Updates, Leaf_Inserts, Leaf_Updates, Leaf_Deletes, Last_User_Read, Last_User_Update
INTO #Result
FROM #R
ORDER BY DatabaseName, SchemaName, TableName, IndexName;
SELECT * FROM #Result;
