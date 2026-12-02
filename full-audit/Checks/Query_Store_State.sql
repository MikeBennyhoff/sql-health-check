-- Query Store state and settings in each user database (SQL Server 2016 and later).
-- Read-only. Loops every online database the login can read; a database that cannot be read is skipped with a warning.
-- SUMMARY-ROWS: 20
CREATE TABLE #Result (DatabaseName sysname, DesiredState nvarchar(60), ActualState nvarchar(60), ReadOnlyReason int NULL, CurrentSizeMB bigint, MaxSizeMB bigint, CaptureMode nvarchar(60), StaleQueryDays bigint, SizeBasedCleanup nvarchar(60));

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000);
SET @t = N'INSERT INTO #Result (DatabaseName, DesiredState, ActualState, ReadOnlyReason, CurrentSizeMB, MaxSizeMB, CaptureMode, StaleQueryDays, SizeBasedCleanup)
SELECT DB_NAME(), desired_state_desc, actual_state_desc, readonly_reason, current_storage_size_mb, max_storage_size_mb, query_capture_mode_desc,
       stale_query_threshold_days, size_based_cleanup_mode_desc
FROM sys.database_query_store_options;';

DECLARE dbc CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases WHERE database_id > 4 AND state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1 ORDER BY name;
OPEN dbc;
FETCH NEXT FROM dbc INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @sql = N'USE ' + QUOTENAME(@db) + N'; ' + @t;
    BEGIN TRY
        EXEC sys.sp_executesql @sql;
    END TRY
    BEGIN CATCH
        SET @m = N'Database ' + @db + N' skipped: ' + ERROR_MESSAGE();
        RAISERROR(N'%s', 10, 1, @m) WITH NOWAIT;
    END CATCH
    FETCH NEXT FROM dbc INTO @db;
END
CLOSE dbc;
DEALLOCATE dbc;

SELECT * FROM #Result;
