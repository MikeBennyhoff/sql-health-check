-- Do we need Enterprise edition? Lists what this server really uses that depends on the edition, and whether Standard edition could run it.
-- Read-only. Evidence: features stored in the databases (sys.dm_db_persisted_sku_features), availability group design, Resource Governor,
-- database snapshots, hardware size and online index jobs in SQL Server Agent.
-- StandardEdition: Yes = Standard can do this on this version; No = Enterprise only on this version; Limited = Standard has it with a lower limit.
-- Evidence: Found = seen directly; Possible = a sign only (for example a maintenance tool that rebuilds online when it can).
-- A server with no rows here has nothing in this list that needs Enterprise. It does not prove it: online restore, online page and file restore,
-- and online index work run from SSIS maintenance plans are not visible from SQL Server.
-- SUMMARY-ROWS: 20
DECLARE @major int = CAST(SERVERPROPERTY('ProductMajorVersion') AS int);
DECLARE @edition nvarchar(128) = CAST(SERVERPROPERTY('Edition') AS nvarchar(128));
DECLARE @isStd bit = CASE WHEN @edition LIKE N'%Enterprise%' OR @edition LIKE N'%Developer%' THEN 0 ELSE 1 END;

CREATE TABLE #Result (Scope varchar(20), DatabaseName sysname NULL, Feature nvarchar(200), StandardEdition varchar(10), Evidence varchar(10), Detail nvarchar(600));

-- 1. Features stored in each database
DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000);
SET @t = N'INSERT INTO #Result
SELECT ~Database~, DB_NAME(), f.feature_name,
       CASE WHEN f.feature_name IN (~Compression~, ~Partitioning~, ~ColumnStoreIndex~, ~InMemoryOLTP~) THEN CASE WHEN ' + CAST(@major AS nvarchar(10)) + N' >= 13 THEN ~Yes~ ELSE ~No~ END
            WHEN f.feature_name = ~TransparentDataEncryption~ THEN CASE WHEN ' + CAST(@major AS nvarchar(10)) + N' >= 15 THEN ~Yes~ ELSE ~No~ END
            ELSE ~Check~ END,
       ~Found~,
       CASE f.feature_name
            WHEN ~Compression~ THEN CAST((SELECT COUNT(*) FROM sys.partitions p JOIN sys.objects o ON o.object_id = p.object_id WHERE o.is_ms_shipped = 0 AND p.data_compression > 0) AS varchar(20)) + ~ compressed partitions~
            WHEN ~Partitioning~ THEN CAST((SELECT COUNT(*) FROM sys.partition_schemes) AS varchar(20)) + ~ partition scheme(s)~
            WHEN ~ColumnStoreIndex~ THEN CAST((SELECT COUNT(*) FROM sys.indexes WHERE type IN (5, 6)) AS varchar(20)) + ~ columnstore index(es)~
            ELSE ~In use in this database~ END
FROM sys.dm_db_persisted_sku_features AS f;';
DECLARE dbc CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases WHERE state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1 AND database_id <> 2 ORDER BY name;
OPEN dbc;
FETCH NEXT FROM dbc INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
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

-- 2. Resource Governor with pools or workload groups of its own
IF EXISTS (SELECT 1 FROM sys.resource_governor_configuration WHERE is_enabled = 1)
BEGIN
    DECLARE @pools int = (SELECT COUNT(*) FROM sys.resource_governor_resource_pools WHERE pool_id > 2);
    DECLARE @groups int = (SELECT COUNT(*) FROM sys.resource_governor_workload_groups WHERE group_id > 2);
    INSERT INTO #Result VALUES ('Instance', NULL, N'Resource Governor', CASE WHEN @major >= 17 THEN 'Yes' ELSE 'No' END, 'Found',
        N'Enabled with ' + CAST(@pools AS nvarchar(10)) + N' pool(s) and ' + CAST(@groups AS nvarchar(10)) + N' workload group(s) of its own');
END

-- 3. Database snapshots
INSERT INTO #Result
SELECT 'Database', name, N'Database snapshot', 'No', 'Found', N'A snapshot of ' + DB_NAME(source_database_id) + N' (database snapshots need Enterprise)'
FROM sys.databases WHERE source_database_id IS NOT NULL;

-- 4. Availability groups beyond what the basic group on Standard allows (2 copies, 1 database, no readable copy, no backups on the copy)
IF CAST(SERVERPROPERTY('IsHadrEnabled') AS int) = 1
BEGIN
    INSERT INTO #Result
    SELECT 'Instance', NULL, N'Availability group ' + g.name,
           CASE WHEN g.basic_features = 1 THEN 'Yes' ELSE 'No' END, 'Found',
           CAST(r.replicas AS nvarchar(10)) + N' copies, ' + CAST(ISNULL(d.dbs, 0) AS nvarchar(10)) + N' database(s)'
           + CASE WHEN r.readable > 0 THEN N', ' + CAST(r.readable AS nvarchar(10)) + N' readable secondary copy(ies)' ELSE N'' END
           + CASE WHEN r.backup_on_sec > 0 THEN N', backups may run on a secondary' ELSE N'' END
           + CASE WHEN g.is_distributed = 1 THEN N', distributed group' ELSE N'' END
           + CASE WHEN r.replicas > 2 THEN N'. More than 2 copies needs Enterprise' ELSE N'' END
           + CASE WHEN ISNULL(d.dbs, 0) > 1 THEN N'. More than 1 database in a group needs Enterprise' ELSE N'' END
           + CASE WHEN r.readable > 0 THEN N'. A readable secondary needs Enterprise' ELSE N'' END
    FROM sys.availability_groups AS g
    CROSS APPLY (SELECT COUNT(*) AS replicas,
                        SUM(CASE WHEN secondary_role_allow_connections > 0 THEN 1 ELSE 0 END) AS readable,
                        SUM(CASE WHEN backup_priority > 0 AND availability_mode >= 0 THEN 1 ELSE 0 END) AS backup_on_sec
                 FROM sys.availability_replicas WHERE group_id = g.group_id) AS r
    OUTER APPLY (SELECT COUNT(*) AS dbs FROM sys.availability_databases_cluster WHERE group_id = g.group_id) AS d;
END

-- 5. Size: Standard uses at most 24 cores and 128 GB of memory for the database engine
DECLARE @cpu int, @mem_mb bigint;
SELECT @cpu = cpu_count, @mem_mb = committed_target_kb / 1024 FROM sys.dm_os_sys_info;
IF @cpu > 24
    INSERT INTO #Result VALUES ('Instance', NULL, N'More than 24 processors', 'Limited', 'Found', CAST(@cpu AS nvarchar(10)) + N' logical processors; Standard edition uses at most 24 cores');
IF @mem_mb > 131072
    INSERT INTO #Result VALUES ('Instance', NULL, N'More than 128 GB of memory in use', 'Limited', 'Found', N'SQL Server is set to use ' + CAST(@mem_mb / 1024 AS nvarchar(20)) + N' GB; Standard edition uses at most 128 GB for the buffer pool');

-- 6. Online index work in Agent jobs (online rebuilds need Enterprise)
BEGIN TRY
    DECLARE @online nvarchar(600);
    SELECT @online = STUFF((SELECT TOP (5) N', ' + j.name
                            FROM msdb.dbo.sysjobs AS j
                            WHERE EXISTS (SELECT 1 FROM msdb.dbo.sysjobsteps s WHERE s.job_id = j.job_id AND REPLACE(REPLACE(CAST(s.command AS nvarchar(max)), N' ', N''), N'?', N'') LIKE N'%ONLINE=ON%')
                            ORDER BY j.name FOR XML PATH(N''), TYPE).value('.', 'nvarchar(600)'), 1, 2, N'');
    IF @online IS NOT NULL
        INSERT INTO #Result VALUES ('Instance', NULL, N'Online index rebuilds', 'No', 'Found', N'Agent job(s) ask for ONLINE = ON: ' + @online);
    DECLARE @ola nvarchar(600);
    SELECT @ola = STUFF((SELECT TOP (5) N', ' + j.name
                         FROM msdb.dbo.sysjobs AS j
                         WHERE EXISTS (SELECT 1 FROM msdb.dbo.sysjobsteps s WHERE s.job_id = j.job_id AND CAST(s.command AS nvarchar(max)) LIKE N'%IndexOptimize%')
                         ORDER BY j.name FOR XML PATH(N''), TYPE).value('.', 'nvarchar(600)'), 1, 2, N'');
    IF @ola IS NOT NULL AND @online IS NULL AND @isStd = 0
        INSERT INTO #Result VALUES ('Instance', NULL, N'Online index rebuilds', 'No', 'Possible', N'Job(s) run IndexOptimize, which rebuilds online on Enterprise when it can: ' + @ola);
END TRY
BEGIN CATCH
    SET @m = N'Agent job text not read: ' + ERROR_MESSAGE();
    RAISERROR(N'%s', 10, 1, @m) WITH NOWAIT;
END CATCH

SELECT * FROM #Result ORDER BY CASE StandardEdition WHEN 'No' THEN 0 WHEN 'Limited' THEN 1 WHEN 'Check' THEN 2 ELSE 3 END, Scope, DatabaseName, Feature;
