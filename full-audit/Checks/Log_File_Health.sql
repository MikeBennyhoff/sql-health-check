-- Transaction log health per database: size, autogrowth, virtual log file (VLF) count, and what is holding the log.
-- Read-only.
-- SUMMARY-ROWS: 20
CREATE TABLE #vlf (database_name sysname, vlf_count int);
DECLARE @db sysname, @did int, @sql nvarchar(max), @m nvarchar(2000);
IF EXISTS (SELECT 1 FROM sys.all_objects WHERE name = N'dm_db_log_info')
BEGIN
    DECLARE dbc CURSOR LOCAL FAST_FORWARD FOR
        SELECT name, database_id FROM sys.databases WHERE state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1;
    OPEN dbc;
    FETCH NEXT FROM dbc INTO @db, @did;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        BEGIN TRY
            SET @sql = N'INSERT INTO #vlf SELECT @n, COUNT(*) FROM sys.dm_db_log_info(' + CONVERT(nvarchar(10), @did) + N');';
            EXEC sys.sp_executesql @sql, N'@n sysname', @n = @db;
        END TRY
        BEGIN CATCH
            SET @m = N'VLF count for ' + @db + N' skipped: ' + ERROR_MESSAGE();
            RAISERROR(N'%s', 10, 1, @m) WITH NOWAIT;
        END CATCH
        FETCH NEXT FROM dbc INTO @db, @did;
    END
    CLOSE dbc;
    DEALLOCATE dbc;
END
ELSE
BEGIN
    SET @m = N'VLF counts need SQL Server 2016 SP2 or later (sys.dm_db_log_info); size and growth are still reported.';
    RAISERROR(N'%s', 10, 1, @m) WITH NOWAIT;
END

SELECT d.name AS DatabaseName, d.recovery_model_desc AS RecoveryModel, d.log_reuse_wait_desc AS LogReuseWait, f.name AS LogFileName,
       f.size / 128 AS SizeMB,
       CASE WHEN f.is_percent_growth = 1 THEN CONVERT(varchar(20), f.growth) + ' %' ELSE CONVERT(varchar(20), f.growth / 128) + ' MB' END AS Growth,
       CASE f.max_size WHEN -1 THEN NULL WHEN 268435456 THEN NULL ELSE f.max_size / 128 END AS MaxSizeMB,
       v.vlf_count AS VlfCount
INTO #Result
FROM sys.databases AS d
JOIN sys.master_files AS f ON f.database_id = d.database_id AND f.type = 1
LEFT JOIN #vlf AS v ON v.database_name = d.name
WHERE d.state_desc = 'ONLINE';

SELECT * FROM #Result;
