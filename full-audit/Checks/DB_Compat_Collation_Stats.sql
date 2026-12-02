-- Per database: compatibility level against the engine version, collation against the server, statistics options, snapshots.
-- Read-only.
-- SUMMARY-ROWS: 20
DECLARE @native int = CONVERT(int, LEFT(CONVERT(varchar(20), SERVERPROPERTY('ProductVersion')), CHARINDEX('.', CONVERT(varchar(20), SERVERPROPERTY('ProductVersion'))) - 1)) * 10;
-- A Managed Instance always reports version 12 (level 120) whatever engine it runs; its master database carries the current level.
IF CONVERT(int, SERVERPROPERTY('EngineEdition')) = 8 SELECT @native = compatibility_level FROM sys.databases WHERE name = N'master';
DECLARE @coll sysname = CONVERT(sysname, SERVERPROPERTY('Collation'));

SELECT d.name AS DatabaseName, d.compatibility_level AS CompatLevel, @native AS EngineLevel, d.collation_name AS CollationName, @coll AS ServerCollation,
       d.is_auto_create_stats_on AS AutoCreateStats, d.is_auto_update_stats_on AS AutoUpdateStats, d.is_auto_update_stats_async_on AS AutoUpdateStatsAsync,
       CASE WHEN d.source_database_id IS NULL THEN 0 ELSE 1 END AS IsSnapshot, d.is_read_only AS IsReadOnly,
       CASE WHEN d.source_database_id IS NOT NULL THEN N'Database snapshot'
            WHEN d.compatibility_level < @native - 20 THEN N'Compatibility level is ' + CONVERT(nvarchar(10), (@native - d.compatibility_level) / 10) + N' versions behind the engine'
            WHEN d.collation_name <> @coll AND d.database_id > 4 THEN N'Collation differs from the server and tempdb; string comparisons with temp tables can fail'
            WHEN d.is_auto_update_stats_on = 0 AND d.database_id > 4 THEN N'Automatic statistics updates are OFF'
            WHEN d.is_auto_create_stats_on = 0 AND d.database_id > 4 THEN N'Automatic statistics creation is OFF'
            ELSE N'' END AS Finding
INTO #Result
FROM sys.databases AS d
WHERE d.state_desc = 'ONLINE';

SELECT * FROM #Result;
