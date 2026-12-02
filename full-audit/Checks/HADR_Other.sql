-- Log shipping, replication and database mirroring in use on this server (availability groups are reported by the AG_ checks).
-- Read-only.
-- SUMMARY-ROWS: 20
CREATE TABLE #Result (Kind varchar(40), DatabaseName sysname NULL, Detail nvarchar(400));

INSERT INTO #Result SELECT 'Log shipping primary', primary_database, N'Backup directory: ' + ISNULL(backup_directory, N'') FROM msdb.dbo.log_shipping_primary_databases;
INSERT INTO #Result SELECT 'Log shipping secondary', secondary_database, N'' FROM msdb.dbo.log_shipping_secondary_databases;
INSERT INTO #Result SELECT 'Replication', name, CASE WHEN is_published = 1 THEN N'Published' WHEN is_merge_published = 1 THEN N'Merge published' WHEN is_subscribed = 1 THEN N'Subscribed'
                                                    WHEN is_distributor = 1 THEN N'Distribution database' END
FROM sys.databases WHERE is_published = 1 OR is_merge_published = 1 OR is_subscribed = 1 OR is_distributor = 1;
INSERT INTO #Result SELECT 'Database mirroring', DB_NAME(database_id), N'Role ' + ISNULL(mirroring_role_desc, N'') + N'; state ' + ISNULL(mirroring_state_desc, N'')
FROM sys.database_mirroring WHERE mirroring_guid IS NOT NULL;

SELECT * FROM #Result;
