-- What this instance's edition and version allow for index rebuilds, so every disable / restore batch can be planned safely:
--   * OnlineRebuild: Enterprise (and Developer, Evaluation, Azure) can rebuild with ONLINE = ON; Standard cannot, a rebuild locks the table for its duration;
--   * ResumableRebuild: SQL Server 2017 or later with online rebuild; a stopped rebuild can resume, and the log does not have to hold it in one go;
--   * WaitAtLowPriority: SQL Server 2014 or later with online rebuild; the rebuild queues behind blocking sessions instead of blocking them.
-- Restoring a disabled index is a REBUILD, so a Standard edition restore of a big index needs a quiet window. Read-only; one row per server.
-- SUMMARY-ROWS: 1
SELECT
       CONVERT(nvarchar(128), SERVERPROPERTY('Edition')) AS Edition,
       CONVERT(int, SERVERPROPERTY('EngineEdition')) AS EngineEdition,
       CONVERT(nvarchar(128), SERVERPROPERTY('ProductVersion')) AS ProductVersion,
       v.Major AS ProductMajorVersion,
       CASE WHEN CONVERT(int, SERVERPROPERTY('EngineEdition')) IN (3, 5, 8) THEN N'Yes' ELSE N'No (rebuilds lock the table)' END AS OnlineRebuild,
       CASE WHEN CONVERT(int, SERVERPROPERTY('EngineEdition')) IN (3, 5, 8) AND (v.Major >= 14 OR CONVERT(int, SERVERPROPERTY('EngineEdition')) = 8) THEN N'Yes' ELSE N'No' END AS ResumableRebuild,   -- a Managed Instance reports version 12 but runs the current engine
       CASE WHEN CONVERT(int, SERVERPROPERTY('EngineEdition')) IN (3, 5, 8) AND v.Major >= 12 THEN N'Yes' ELSE N'No' END AS WaitAtLowPriority,
       CASE WHEN CONVERT(int, SERVERPROPERTY('EngineEdition')) IN (3, 5, 8) THEN N'Yes' ELSE N'No' END AS ParallelIndexOperations,
       (SELECT CONVERT(int, value_in_use) FROM sys.configurations WHERE name = N'max degree of parallelism') AS ServerMaxdop
INTO #Result
FROM (SELECT CONVERT(int, PARSENAME(CONVERT(nvarchar(128), SERVERPROPERTY('ProductVersion')), 4)) AS Major) AS v;
SELECT * FROM #Result;
