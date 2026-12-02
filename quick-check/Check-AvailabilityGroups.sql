/*============================================================================
  Always On Availability Group check  (read-only)
  Requires: SQL Server 2016 or later, run as sysadmin (or VIEW SERVER STATE).
            No GO batches - run the whole script in SSMS.
  Run on   : the PRIMARY replica. The DMVs only show every replica's state
             from the primary; a secondary sees itself only.
  Output   : one result set of findings, same columns as SqlQuickCheck.sql
             1 = Critical, 2 = High, 3 = Medium, 4 = Low / Info
============================================================================*/

/*============================================================== SETTINGS */
DECLARE @LagSeconds        int = 14400;  -- alert when a secondary is more than this far behind the primary (4 h)
DECLARE @WarnLagSeconds    int = 900;    -- warn above this (15 min)
DECLARE @RedoQueueWarnMB   int = 1024;   -- warn when a secondary's redo queue is bigger than this
/*======================================================================*/

SET NOCOUNT ON;
SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;

IF OBJECT_ID('tempdb..#Findings') IS NOT NULL DROP TABLE #Findings;
CREATE TABLE #Findings
(
    Priority       tinyint        NOT NULL,
    Category       nvarchar(50)   NOT NULL,
    CheckName      nvarchar(200)  NOT NULL,
    DatabaseName   sysname        NULL,
    Details        nvarchar(max)  NULL,
    Recommendation nvarchar(max)  NULL
);

IF ISNULL(CAST(SERVERPROPERTY('IsHadrEnabled') AS int), 0) <> 1
BEGIN
    INSERT #Findings VALUES (4, 'Availability', 'Always On not enabled on this server', NULL,
        'SERVERPROPERTY(IsHadrEnabled) = 0 - nothing to check here.',
        'Run this script on a replica of the AG.');
    GOTO ShowResults;
END;

IF NOT EXISTS (SELECT 1 FROM sys.availability_groups)
BEGIN
    INSERT #Findings VALUES (4, 'Availability', 'Always On enabled but no Availability Group on this server', NULL,
        'sys.availability_groups is empty.', 'Nothing to check.');
    GOTO ShowResults;
END;

/*------------------------------------------------ Where this script is running */
INSERT #Findings
SELECT CASE WHEN ars.role_desc = 'PRIMARY' THEN 4 ELSE 3 END,
       'Availability',
       CASE WHEN ars.role_desc = 'PRIMARY' THEN 'Running on the primary (info)'
            ELSE 'Running on a SECONDARY - partial view' END,
       NULL,
       CONCAT('AG ', ag.name, ' | this replica is ', ars.role_desc, ' | primary = ', ags.primary_replica,
              ' | listener = ', ISNULL((SELECT TOP (1) l.dns_name + ':' + CAST(l.port AS varchar(6))
                                        FROM sys.availability_group_listeners l WHERE l.group_id = ag.group_id), 'NONE')),
       CASE WHEN ars.role_desc = 'PRIMARY' THEN ''
            ELSE CONCAT('A secondary only sees itself. Re-run on ', ags.primary_replica, ' for the full picture.') END
FROM sys.availability_groups ag
JOIN sys.dm_hadr_availability_group_states ags ON ags.group_id = ag.group_id
JOIN sys.dm_hadr_availability_replica_states ars ON ars.group_id = ag.group_id AND ars.is_local = 1;

/*----------------------------------------------------------- AG health */
INSERT #Findings
SELECT CASE ags.synchronization_health_desc WHEN 'NOT_HEALTHY' THEN 1 ELSE 2 END,
       'Availability', 'Availability Group not healthy', NULL,
       CONCAT('AG ', ag.name, ' | health = ', ags.synchronization_health_desc,
              ' | primary = ', ags.primary_replica),
       'Check the replica and database rows below; look at the AlwaysOn_health extended event session for the cause.'
FROM sys.availability_groups ag
JOIN sys.dm_hadr_availability_group_states ags ON ags.group_id = ag.group_id
WHERE ags.synchronization_health_desc <> 'HEALTHY';

/* No listener: applications connect to a node name and do not follow a failover */
INSERT #Findings
SELECT 3, 'Availability', 'AG has no listener', NULL,
       CONCAT('AG ', ag.name, ' has no listener - clients must connect to a replica name.'),
       'Add a listener so connections follow the primary after a failover.'
FROM sys.availability_groups ag
WHERE NOT EXISTS (SELECT 1 FROM sys.availability_group_listeners l WHERE l.group_id = ag.group_id);

/*-------------------------------------------------------- Replica health */
INSERT #Findings
SELECT CASE WHEN ars.connected_state_desc = 'DISCONNECTED' OR ars.synchronization_health_desc = 'NOT_HEALTHY' THEN 1 ELSE 2 END,
       'Availability', 'AG replica has issues', NULL,
       CONCAT('AG ', ag.name, ' | replica ', ar.replica_server_name,
              ' | role = ', ISNULL(ars.role_desc, 'UNKNOWN'),
              ' | connected = ', ISNULL(ars.connected_state_desc, 'UNKNOWN'),
              ' | operational = ', ISNULL(ars.operational_state_desc, 'UNKNOWN'),
              ' | health = ', ISNULL(ars.synchronization_health_desc, 'UNKNOWN'),
              ' | mode = ', ar.availability_mode_desc, ' / ', ar.failover_mode_desc),
       CASE WHEN ars.connected_state_desc = 'DISCONNECTED'
            THEN 'The replica is not reachable: check the service, endpoint (port 5022), firewall and endpoint permissions.'
            ELSE 'Check the SQL error log on that replica.' END
FROM sys.availability_groups ag
JOIN sys.availability_replicas ar ON ar.group_id = ag.group_id
LEFT JOIN sys.dm_hadr_availability_replica_states ars ON ars.replica_id = ar.replica_id
WHERE ISNULL(ars.connected_state_desc, 'DISCONNECTED') <> 'CONNECTED'
   OR ISNULL(ars.synchronization_health_desc, 'NOT_HEALTHY') <> 'HEALTHY'
   OR ISNULL(ars.operational_state_desc, '') NOT IN ('ONLINE', '');   -- '' = remote replica not reporting operational state

/* Automatic failover that cannot happen: the sync partner is not synchronized */
INSERT #Findings
SELECT 1, 'Availability', 'Automatic failover target is not synchronized', DB_NAME(drs.database_id),
       CONCAT('AG ', ag.name, ' | replica ', ar.replica_server_name, ' is SYNCHRONOUS / AUTOMATIC but database state = ',
              drs.synchronization_state_desc, CASE WHEN drs.is_suspended = 1 THEN ' (SUSPENDED)' ELSE '' END),
       'Automatic failover needs every database on that replica SYNCHRONIZED. Resume / fix the database or expect a failover to fail.'
FROM sys.availability_groups ag
JOIN sys.availability_replicas ar ON ar.group_id = ag.group_id
JOIN sys.dm_hadr_database_replica_states drs ON drs.replica_id = ar.replica_id
WHERE ar.availability_mode_desc = 'SYNCHRONOUS_COMMIT'
  AND ar.failover_mode_desc = 'AUTOMATIC'
  AND drs.is_primary_replica = 0
  AND (drs.synchronization_state_desc <> 'SYNCHRONIZED' OR drs.is_suspended = 1);

/*-------------------------------------------------------- Database health */
INSERT #Findings
SELECT CASE WHEN drs.is_suspended = 1 OR drs.synchronization_health_desc = 'NOT_HEALTHY' THEN 1 ELSE 2 END,
       'Availability', 'AG database has issues', adc.database_name,
       CONCAT('AG ', ag.name, ' | replica ', ar.replica_server_name,
              ' | state = ', drs.synchronization_state_desc,
              ' | health = ', drs.synchronization_health_desc,
              CASE WHEN drs.is_suspended = 1 THEN ' | SUSPENDED: ' + ISNULL(drs.suspend_reason_desc, '?') ELSE '' END),
       CASE WHEN drs.is_suspended = 1
            THEN 'ALTER DATABASE [..] SET HADR RESUME on that replica after fixing the cause (disk full, log file issue, manual suspend).'
            ELSE 'Check the error log on that replica; a NOT SYNCHRONIZING database is not being protected.' END
FROM sys.availability_groups ag
JOIN sys.availability_replicas ar ON ar.group_id = ag.group_id
JOIN sys.dm_hadr_database_replica_states drs ON drs.replica_id = ar.replica_id
JOIN sys.availability_databases_cluster adc ON adc.group_database_id = drs.group_database_id
WHERE drs.is_suspended = 1
   OR drs.synchronization_health_desc <> 'HEALTHY'
   OR (ar.availability_mode_desc = 'SYNCHRONOUS_COMMIT'  AND drs.synchronization_state_desc <> 'SYNCHRONIZED')
   OR (ar.availability_mode_desc = 'ASYNCHRONOUS_COMMIT' AND drs.synchronization_state_desc NOT IN ('SYNCHRONIZING', 'SYNCHRONIZED'));

/* A database in the AG on the cluster but missing from this replica (never joined / removed) */
INSERT #Findings
SELECT 2, 'Availability', 'AG database not joined on a replica', adc.database_name,
       CONCAT('AG ', ag.name, ' | replica ', ar.replica_server_name, ' has no copy of this database.'),
       'Restore the database (full + log, NORECOVERY) on that replica and join it, or use automatic seeding.'
FROM sys.availability_groups ag
JOIN sys.availability_databases_cluster adc ON adc.group_id = ag.group_id
JOIN sys.availability_replicas ar ON ar.group_id = ag.group_id
WHERE NOT EXISTS (SELECT 1 FROM sys.dm_hadr_database_replica_states drs
                  WHERE drs.replica_id = ar.replica_id AND drs.group_database_id = adc.group_database_id);

/*------------------------------------------------------------ Lag / RPO */
/* secondary_lag_seconds exists from SQL 2016. last_commit_time on the secondary row vs the
   primary row is the data you would lose if the primary died right now.                  */
INSERT #Findings
SELECT CASE WHEN lag.lag_seconds >= @LagSeconds THEN 1
            WHEN lag.lag_seconds >= @WarnLagSeconds OR drs.redo_queue_size >= @RedoQueueWarnMB * 1024 THEN 2
            ELSE 3 END,
       'Availability', 'Secondary is behind the primary', adc.database_name,
       CONCAT('AG ', ag.name, ' | replica ', ar.replica_server_name, ' (', ar.availability_mode_desc, ')',
              ' | behind by ', lag.lag_seconds, ' s',
              ' | send queue ', drs.log_send_queue_size / 1024, ' MB',
              ' | redo queue ', drs.redo_queue_size / 1024, ' MB',
              ' | redo rate ', drs.redo_rate / 1024, ' MB/s',
              ' | secondary last commit ', CONVERT(varchar(19), drs.last_commit_time, 120)),
       CASE WHEN drs.log_send_queue_size > drs.redo_queue_size
            THEN 'Log is not reaching the secondary fast enough: network or primary log generation. Check the link and large transactions.'
            ELSE 'The secondary cannot redo fast enough: look at I/O on the secondary data/log drives and blocking by readable-secondary queries.' END
FROM sys.availability_groups ag
JOIN sys.availability_replicas ar ON ar.group_id = ag.group_id
JOIN sys.dm_hadr_database_replica_states drs ON drs.replica_id = ar.replica_id
JOIN sys.availability_databases_cluster adc ON adc.group_database_id = drs.group_database_id
CROSS APPLY (SELECT ISNULL(drs.secondary_lag_seconds,
                           DATEDIFF(SECOND, drs.last_commit_time,
                                    (SELECT p.last_commit_time FROM sys.dm_hadr_database_replica_states p
                                     WHERE p.group_database_id = drs.group_database_id AND p.is_primary_replica = 1))) AS lag_seconds) lag
WHERE drs.is_primary_replica = 0
  AND drs.is_suspended = 0
  AND (lag.lag_seconds >= @WarnLagSeconds OR drs.redo_queue_size >= @RedoQueueWarnMB * 1024);

/*------------------------------------------------------ Cluster members */
INSERT #Findings
SELECT 2, 'Availability', 'Cluster node not up', NULL,
       CONCAT('Node ', cm.member_name, ' (', cm.member_type_desc, ') state = ', cm.member_state_desc),
       'A node that is down is not a failover target. Check the Windows cluster (Failover Cluster Manager / Get-ClusterNode).'
FROM sys.dm_hadr_cluster_members cm
WHERE cm.member_state_desc <> 'CLUSTER_MEMBER_STATE_UP';

/*---------------------------------------------------- Summary (info rows) */
INSERT #Findings
SELECT 4, 'Availability', 'AG replica summary (info)', NULL,
       CONCAT('AG ', ag.name, ' | ', ar.replica_server_name, ' | ', ISNULL(ars.role_desc, 'UNKNOWN'),
              ' | ', ar.availability_mode_desc, ' / ', ar.failover_mode_desc,
              ' | readable = ', ar.secondary_role_allow_connections_desc,
              ' | backup priority = ', ar.backup_priority,
              ' | databases = ', (SELECT COUNT(*) FROM sys.dm_hadr_database_replica_states d WHERE d.replica_id = ar.replica_id)),
       ''
FROM sys.availability_groups ag
JOIN sys.availability_replicas ar ON ar.group_id = ag.group_id
LEFT JOIN sys.dm_hadr_availability_replica_states ars ON ars.replica_id = ar.replica_id;

IF NOT EXISTS (SELECT 1 FROM #Findings WHERE Priority < 4)
    INSERT #Findings VALUES (4, 'Availability', 'No AG problems found', NULL, 'Every replica connected and healthy, every database synchronized, no lag over threshold.', '');

/*=============================================================== Results */
ShowResults:
SELECT ROW_NUMBER() OVER (ORDER BY Priority, Category, CheckName, DatabaseName) AS [#],
       CONVERT(varchar(19), GETDATE(), 120)                              AS RunDate,
       CAST(@@SERVERNAME AS nvarchar(128))                               AS ServerName,
       CONCAT(CAST(SERVERPROPERTY('Edition') AS nvarchar(60)), ' ', CAST(SERVERPROPERTY('ProductLevel') AS nvarchar(20)),
              ' (build ', CAST(SERVERPROPERTY('ProductVersion') AS nvarchar(30)), ')') AS ServerVersion,
       Priority,
       CASE Priority WHEN 1 THEN 'Critical' WHEN 2 THEN 'High' WHEN 3 THEN 'Medium' ELSE 'Low/Info' END AS Severity,
       Category,
       CheckName,
       ISNULL(DatabaseName, '')                                          AS DatabaseName,
       LTRIM(RTRIM(REPLACE(REPLACE(REPLACE(ISNULL(Details, ''),        CHAR(13), ' '), CHAR(10), ' '), CHAR(9), ' '))) AS Details,
       LTRIM(RTRIM(REPLACE(REPLACE(REPLACE(ISNULL(Recommendation, ''), CHAR(13), ' '), CHAR(10), ' '), CHAR(9), ' '))) AS Recommendation
FROM #Findings
ORDER BY [#];
