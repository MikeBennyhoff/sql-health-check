-- The settings that change which indexes the optimizer uses and what an index costs, one row per user database, so every other index finding can
-- be read in context:
--   * compatibility level and the legacy cardinality estimator (a different level or estimator picks different plans, so an index "unused" under
--     one setting can be needed under another);
--   * database-scoped MAXDOP, parameter sniffing and optimizer-hotfix settings (SQL Server 2016 and later; blank on older versions);
--   * automatic statistics creation and update, and whether the update is asynchronous;
--   * read committed snapshot and snapshot isolation (they change locking, and so blocking, and add version-store load);
--   * Query Store on or off;
--   * server-wide: max degree of parallelism, cost threshold for parallelism and optimize for ad hoc workloads (repeated on every row).
-- Read-only, metadata only; no setting is changed.
-- SUMMARY-ROWS: 20
CREATE TABLE #R (
    DatabaseName sysname, CompatibilityLevel int, LegacyCardinalityEstimation nvarchar(60) NULL, DbScopedMaxdop nvarchar(60) NULL,
    ParameterSniffing nvarchar(60) NULL, QueryOptimizerHotfixes nvarchar(60) NULL, AutoCreateStats bit, AutoUpdateStats bit, AutoUpdateStatsAsync bit,
    ReadCommittedSnapshot bit, SnapshotIsolation nvarchar(60), QueryStoreOn bit NULL);

INSERT INTO #R (DatabaseName, CompatibilityLevel, AutoCreateStats, AutoUpdateStats, AutoUpdateStatsAsync, ReadCommittedSnapshot, SnapshotIsolation)
SELECT name, compatibility_level, is_auto_create_stats_on, is_auto_update_stats_on, is_auto_update_stats_async_on, is_read_committed_snapshot_on, snapshot_isolation_state_desc
FROM sys.databases WHERE database_id > 4 AND state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1;
IF COL_LENGTH('sys.databases', 'is_query_store_on') IS NOT NULL
    EXEC (N'UPDATE r SET QueryStoreOn = d.is_query_store_on FROM #R AS r JOIN sys.databases AS d ON d.name = r.DatabaseName');

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000);
DECLARE dbc CURSOR LOCAL FAST_FORWARD FOR SELECT DatabaseName FROM #R ORDER BY DatabaseName;
OPEN dbc;
FETCH NEXT FROM dbc INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @t = N'
IF OBJECT_ID(N~sys.database_scoped_configurations~) IS NOT NULL
BEGIN
    UPDATE #R SET
        LegacyCardinalityEstimation = (SELECT CONVERT(nvarchar(60), value) FROM sys.database_scoped_configurations WHERE name = N~LEGACY_CARDINALITY_ESTIMATION~),
        DbScopedMaxdop              = (SELECT CONVERT(nvarchar(60), value) FROM sys.database_scoped_configurations WHERE name = N~MAXDOP~),
        ParameterSniffing           = (SELECT CONVERT(nvarchar(60), value) FROM sys.database_scoped_configurations WHERE name = N~PARAMETER_SNIFFING~),
        QueryOptimizerHotfixes      = (SELECT CONVERT(nvarchar(60), value) FROM sys.database_scoped_configurations WHERE name = N~QUERY_OPTIMIZER_HOTFIXES~)
    WHERE DatabaseName = DB_NAME();
END';
    SET @sql = N'USE ' + QUOTENAME(@db) + N'; ' + REPLACE(@t, N'~', N'''');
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

SELECT
       r.DatabaseName, r.CompatibilityLevel, r.LegacyCardinalityEstimation, r.DbScopedMaxdop, r.ParameterSniffing, r.QueryOptimizerHotfixes,
       r.AutoCreateStats, r.AutoUpdateStats, r.AutoUpdateStatsAsync, r.ReadCommittedSnapshot, r.SnapshotIsolation, r.QueryStoreOn,
       (SELECT CONVERT(int, value_in_use) FROM sys.configurations WHERE name = N'max degree of parallelism') AS ServerMaxdop,
       (SELECT CONVERT(int, value_in_use) FROM sys.configurations WHERE name = N'cost threshold for parallelism') AS CostThreshold,
       (SELECT CONVERT(int, value_in_use) FROM sys.configurations WHERE name = N'optimize for ad hoc workloads') AS OptimizeForAdHoc
INTO #Result
FROM #R AS r
ORDER BY r.DatabaseName;
SELECT * FROM #Result;
