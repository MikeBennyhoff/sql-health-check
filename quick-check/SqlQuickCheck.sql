/*============================================================================
  SQL Server Health Check  (read-only)
  Requires: SQL Server 2016 or later (on-prem / VM), run as sysadmin.
            No GO batches - run the whole script in SSMS.
  Output : one result set of findings, ordered by Priority
           1 = Critical, 2 = High, 3 = Medium, 4 = Low / Info
============================================================================*/
/*============================================================== SETTINGS
  Change these to match your policy. Everything else is automatic.   */
DECLARE @FullDays           int = 7;    -- alert if no regular (non copy-only) FULL backup in this many days
DECLARE @DiffHours          int = 36;   -- if differentials are in use, alert if none in this many hours
DECLARE @LogHours           int = 24;   -- FULL/BULK_LOGGED databases: alert if no LOG backup in this many hours
DECLARE @BackupHistoryDays  int = 30;   -- look back this many days for differentials in use, backups to NUL and backups outside the backup tool
DECLARE @BackupToolDevice   nvarchar(260) = N'';  -- LIKE pattern of the backup tool's device name; any backup NOT matching it is reported.
                                        --   NetBackup = N'VNBU%'   (its VDI device names start VNBU0-...)
                                        --   blank = check off (native disk backups are the backup tool)
DECLARE @LogDays            int = 7;    -- error log, Agent log, failed logins and failed jobs: look back this many days
DECLARE @CheckFragmentation bit = 0;    -- 1 = also scan index fragmentation (slow on large databases; off by default)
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

/*------------------------------------------------------ Server build / version */
DECLARE @ProductVersion nvarchar(50) = CAST(SERVERPROPERTY('ProductVersion') AS nvarchar(50));
DECLARE @Major int = CAST(PARSENAME(@ProductVersion, 4) AS int);
DECLARE @Build int = CAST(PARSENAME(@ProductVersion, 2) AS int);
DECLARE @VersionName nvarchar(30) =
    CASE @Major WHEN 13 THEN N'SQL Server 2016' WHEN 14 THEN N'SQL Server 2017'
                WHEN 15 THEN N'SQL Server 2019' WHEN 16 THEN N'SQL Server 2022'
                WHEN 17 THEN N'SQL Server 2025' ELSE CONCAT(N'Unknown (major ', @Major, N')') END;
DECLARE @SupportEnds date =
    CASE @Major WHEN 13 THEN '2026-07-14' WHEN 14 THEN '2027-10-12' WHEN 15 THEN '2030-01-08'
                WHEN 16 THEN '2033-01-11' END;   -- end of extended support

IF @Major < 13 OR CAST(SERVERPROPERTY('EngineEdition') AS int) IN (5, 6, 8, 9, 11)
BEGIN
    INSERT #Findings VALUES (1, 'Server', 'Unsupported server for this health check', NULL,
        CONCAT('Found build ', @ProductVersion, ', EngineEdition ', CAST(SERVERPROPERTY('EngineEdition') AS int), '.'),
        'This script needs on-prem/VM SQL Server 2016 or later. No other checks were run.');
    GOTO ShowResults;
END

INSERT #Findings
SELECT 4, 'Server', 'Server build', NULL,
       CONCAT(@@SERVERNAME, ' | ', @VersionName, ' ',
              CAST(SERVERPROPERTY('ProductLevel') AS nvarchar(20)),
              ISNULL(' ' + CAST(SERVERPROPERTY('ProductUpdateLevel') AS nvarchar(20)), ''),
              ISNULL(' (' + CAST(SERVERPROPERTY('ProductUpdateReference') AS nvarchar(20)) + ')', ''),
              ' | build ', @ProductVersion,
              ' | ', CAST(SERVERPROPERTY('Edition') AS nvarchar(100)),
              ' | ', CASE WHEN CAST(SERVERPROPERTY('IsClustered') AS int) = 1 THEN 'FCI ' ELSE '' END,
              CASE WHEN CAST(SERVERPROPERTY('IsHadrEnabled') AS int) = 1 THEN 'AG-enabled ' ELSE '' END,
              '| ', cpu_count, ' logical CPUs, ', physical_memory_kb / 1024, ' MB RAM',
              ' | up since ', CONVERT(varchar(19), sqlserver_start_time, 120),
              ' (', DATEDIFF(DAY, sqlserver_start_time, SYSDATETIME()), ' days)'),
       'CPU, deadlock, top-query and I/O figures only reflect activity since startup.'
FROM sys.dm_os_sys_info;

IF @SupportEnds IS NOT NULL AND @SupportEnds < CAST(GETDATE() AS date)
    INSERT #Findings VALUES (1, 'Server', 'SQL Server version out of support', NULL,
        CONCAT(@VersionName, ' extended support ended ', CONVERT(varchar(10), @SupportEnds, 120),
               '. No security fixes are being released.'),
        'Plan an upgrade to a supported version (2022 or later).');
ELSE IF @SupportEnds IS NOT NULL AND @SupportEnds < DATEADD(MONTH, 18, GETDATE())
    INSERT #Findings VALUES (2, 'Server', 'SQL Server version nearing end of support', NULL,
        CONCAT(@VersionName, ' extended support ends ', CONVERT(varchar(10), @SupportEnds, 120)),
        'Start planning the upgrade.');

-- Final servicing baselines for versions that no longer get CUs
IF (@Major = 13 AND @Build < 6300) OR (@Major = 14 AND @Build < 3456)
    INSERT #Findings VALUES (2, 'Server', 'Not on the final service pack / CU', NULL,
        CONCAT('Build ', @ProductVersion, ' - final servicing build is ',
               CASE @Major WHEN 13 THEN '13.0.6300 (SP3) plus latest GDR' ELSE '14.0.3456 (CU31) plus latest GDR' END),
        'Apply the final SP/CU and latest security update.');

/*---------------------------------------------------------- Database state */
INSERT #Findings
SELECT CASE WHEN state_desc IN ('OFFLINE', 'RESTORING') THEN 3 ELSE 1 END, 'Availability', 'Database not ONLINE', name,
       CONCAT('State: ', state_desc),
       'Investigate immediately (SUSPECT / RECOVERY_PENDING / EMERGENCY / OFFLINE).'
FROM sys.databases
WHERE state_desc <> 'ONLINE';

INSERT #Findings
SELECT 1, 'Integrity', 'Suspect pages recorded', DB_NAME(database_id),
       CONCAT(COUNT(*), ' page(s), last at ', CONVERT(varchar(19), MAX(last_update_date), 120)),
       'Run DBCC CHECKDB now; check storage for I/O errors.'
FROM msdb.dbo.suspect_pages
WHERE event_type IN (1, 2, 3)   -- 823/unknown, bad checksum, torn page (4/5/7 = already restored/repaired/deallocated)
GROUP BY database_id;

/*------------------------------------------------------------------ Backups */
/* Thresholds are set in the SETTINGS block at the top of the script. */

/* COPY_ONLY backups do not reset the differential base or the log chain, so they
   are not counted as the "real" full/log backups.                              */
IF OBJECT_ID('tempdb..#Bk') IS NOT NULL DROP TABLE #Bk;
SELECT d.name, d.recovery_model_desc,
       MAX(CASE WHEN b.type = 'D' AND b.is_copy_only = 0 THEN b.backup_finish_date END) AS LastFull,
       MAX(CASE WHEN b.type = 'D' AND b.is_copy_only = 1 THEN b.backup_finish_date END) AS LastCopyOnlyFull,
       MAX(CASE WHEN b.type = 'I'                        THEN b.backup_finish_date END) AS LastDiff,
       MAX(CASE WHEN b.type = 'L' AND b.is_copy_only = 0 THEN b.backup_finish_date END) AS LastLog,
       SUM(CASE WHEN b.type = 'I' AND b.backup_finish_date >= DATEADD(DAY, -@BackupHistoryDays, GETDATE()) THEN 1 ELSE 0 END) AS DiffsRecent
INTO #Bk
FROM sys.databases d
LEFT JOIN msdb.dbo.backupset b
       ON b.database_name = d.name
      -- backups written to NUL are thrown away, so they never count as a backup
      AND NOT EXISTS (SELECT 1 FROM msdb.dbo.backupmediafamily mf
                      WHERE mf.media_set_id = b.media_set_id
                        AND (mf.physical_device_name IN ('NUL', 'NUL:', '\\.\NUL', '/dev/null')))
WHERE d.database_id <> 2 AND d.state_desc = 'ONLINE' AND d.source_database_id IS NULL
  AND sys.fn_hadr_backup_is_preferred_replica(d.name) = 1   -- AG: backups may run on another replica (always 1 outside an AG)
GROUP BY d.name, d.recovery_model_desc;

/* Backups to NUL in the last @BackupHistoryDays days. A LOG backup to NUL truncates the log and
   breaks the restore chain - point-in-time restore past it is impossible.      */
INSERT #Findings
SELECT CASE WHEN MAX(CASE WHEN b.type = 'L' THEN 1 ELSE 0 END) = 1 THEN 1 ELSE 2 END,
       'Backup', 'Backup written to NUL (discarded)', b.database_name,
       CONCAT(COUNT(*), ' backup(s) to NUL: ',
              SUM(CASE WHEN b.type = 'D' THEN 1 ELSE 0 END), ' full, ',
              SUM(CASE WHEN b.type = 'I' THEN 1 ELSE 0 END), ' diff, ',
              SUM(CASE WHEN b.type = 'L' THEN 1 ELSE 0 END), ' log | last ',
              CONVERT(varchar(19), MAX(b.backup_finish_date), 120), ' by ',
              (SELECT TOP (1) x.user_name FROM msdb.dbo.backupset x
               JOIN msdb.dbo.backupmediafamily xm ON xm.media_set_id = x.media_set_id
               WHERE x.database_name = b.database_name
                 AND xm.physical_device_name IN ('NUL', 'NUL:', '\\.\NUL', '/dev/null')
               ORDER BY x.backup_finish_date DESC)),
       CASE WHEN MAX(CASE WHEN b.type = 'L' THEN 1 ELSE 0 END) = 1
            THEN 'Log backups to NUL break the log chain. Stop this job/script, take a full backup now, then restart real log backups.'
            ELSE 'Full/diff backups to NUL protect nothing and a non-COPY_ONLY one resets the differential base. Remove this job/script.' END
FROM msdb.dbo.backupset b
JOIN msdb.dbo.backupmediafamily mf ON mf.media_set_id = b.media_set_id
WHERE mf.physical_device_name IN ('NUL', 'NUL:', '\\.\NUL', '/dev/null')
  AND b.backup_finish_date >= DATEADD(DAY, -@BackupHistoryDays, GETDATE())
GROUP BY b.database_name;

/* Backups taken OUTSIDE the backup tool (@BackupToolDevice) in the last @BackupHistoryDays days -
   typically someone running BACKUP DATABASE to a disk file by hand. A non-COPY_ONLY full moves
   the differential base so the tool's next differential is useless; a non-COPY_ONLY log backup
   diverts the log chain so the tool's log backups fail until its next full. COPY_ONLY backups
   are harmless and are listed as Info only.
   msdb history is local to the server the backup ran on: on an AG, run this on the primary.   */
IF ISNULL(@BackupToolDevice, N'') <> N''
INSERT #Findings
SELECT CASE WHEN SUM(CASE WHEN b.type = 'L' AND b.is_copy_only = 0 THEN 1 ELSE 0 END) > 0 THEN 1
            WHEN SUM(CASE WHEN b.is_copy_only = 0 THEN 1 ELSE 0 END) > 0            THEN 2
            ELSE 4 END,
       'Backup',
       CASE WHEN SUM(CASE WHEN b.is_copy_only = 0 THEN 1 ELSE 0 END) > 0
            THEN 'Backup taken outside the backup tool'
            ELSE 'COPY_ONLY backup taken outside the backup tool (info)' END,
       b.database_name,
       CONCAT(COUNT(*), ' backup(s) not matching ''', @BackupToolDevice, ''': ',
              SUM(CASE WHEN b.type = 'D' AND b.is_copy_only = 0 THEN 1 ELSE 0 END), ' full, ',
              SUM(CASE WHEN b.type = 'I'                        THEN 1 ELSE 0 END), ' diff, ',
              SUM(CASE WHEN b.type = 'L' AND b.is_copy_only = 0 THEN 1 ELSE 0 END), ' log, ',
              SUM(CASE WHEN b.is_copy_only = 1                  THEN 1 ELSE 0 END), ' copy-only',
              ' | last ', CONVERT(varchar(19), MAX(b.backup_finish_date), 120),
              ' by ', x.user_name, ' to ', x.physical_device_name),
       CASE WHEN SUM(CASE WHEN b.type = 'L' AND b.is_copy_only = 0 THEN 1 ELSE 0 END) > 0
            THEN 'The log chain was diverted - the backup tool''s log backups fail until its next full. Tell the backup admin to run a full now, and make ad-hoc backups COPY_ONLY.'
            WHEN SUM(CASE WHEN b.is_copy_only = 0 THEN 1 ELSE 0 END) > 0
            THEN 'The differential base moved - the backup tool''s next differential is unusable. Tell the backup admin to run a full now, and make ad-hoc backups COPY_ONLY.'
            ELSE 'No action - COPY_ONLY backups do not affect the backup tool''s chain.' END
FROM msdb.dbo.backupset b
CROSS APPLY (SELECT TOP (1) x.user_name, xm.physical_device_name
             FROM msdb.dbo.backupset x
             JOIN msdb.dbo.backupmediafamily xm ON xm.media_set_id = x.media_set_id
             WHERE x.database_name = b.database_name
               AND xm.physical_device_name NOT LIKE @BackupToolDevice
               AND xm.physical_device_name NOT IN ('NUL', 'NUL:', '\\.\NUL', '/dev/null')
               AND x.backup_finish_date >= DATEADD(DAY, -@BackupHistoryDays, GETDATE())
             ORDER BY x.backup_finish_date DESC, xm.family_sequence_number) x
WHERE b.backup_finish_date >= DATEADD(DAY, -@BackupHistoryDays, GETDATE())
  -- EXISTS, not a join: a striped backup has several media families and would count more than once
  AND EXISTS (SELECT 1 FROM msdb.dbo.backupmediafamily mf
              WHERE mf.media_set_id = b.media_set_id
                AND mf.physical_device_name NOT LIKE @BackupToolDevice
                AND mf.physical_device_name NOT IN ('NUL', 'NUL:', '\\.\NUL', '/dev/null'))   -- NUL has its own finding above
GROUP BY b.database_name, x.user_name, x.physical_device_name;

INSERT #Findings
SELECT 1, 'Backup',
       CASE WHEN LastCopyOnlyFull >= DATEADD(DAY, -@FullDays, GETDATE())
            THEN 'No recent full backup (only COPY_ONLY)' ELSE 'No recent full backup' END,
       name,
       CONCAT('Last full: ', ISNULL(CONVERT(varchar(19), LastFull, 120), 'NEVER'),
              ' | last copy-only full: ', ISNULL(CONVERT(varchar(19), LastCopyOnlyFull, 120), 'none'),
              ' | last diff: ', ISNULL(CONVERT(varchar(19), LastDiff, 120), 'none')),
       CASE WHEN LastCopyOnlyFull >= DATEADD(DAY, -@FullDays, GETDATE())
            THEN 'Recent fulls are COPY_ONLY (ad-hoc copies) - the scheduled full backup is not running. Fix the backup job.'
            ELSE CONCAT('Take a full backup; schedule full backups at least every ', @FullDays, ' days.') END
FROM #Bk
WHERE LastFull IS NULL OR LastFull < DATEADD(DAY, -@FullDays, GETDATE())
UNION ALL
SELECT 1, 'Backup', 'FULL/BULK_LOGGED recovery without recent log backup', name,
       CONCAT('Recovery: ', recovery_model_desc, ' | last log (excl. copy-only): ',
              ISNULL(CONVERT(varchar(19), LastLog, 120), 'NEVER')),
       'Schedule log backups (e.g. every 15 min) or switch to SIMPLE if point-in-time restore is not needed.'
FROM #Bk
WHERE recovery_model_desc <> 'SIMPLE' AND name <> 'model'
  AND (LastLog IS NULL OR LastLog < DATEADD(HOUR, -@LogHours, GETDATE()))
UNION ALL
/* Differentials were being taken (seen in last @BackupHistoryDays days) but have stopped, and no
   newer full covers the gap.                                                    */
SELECT 2, 'Backup', 'Differential backups have stopped', name,
       CONCAT('Last diff: ', CONVERT(varchar(19), LastDiff, 120),
              ' | last full: ', ISNULL(CONVERT(varchar(19), LastFull, 120), 'NEVER'),
              ' | ', DiffsRecent, ' diff(s) in last ', @BackupHistoryDays, ' days'),
       CONCAT('Check the differential backup job; expected at least every ', @DiffHours, ' hours.')
FROM #Bk
WHERE DiffsRecent > 0
  AND LastDiff < DATEADD(HOUR, -@DiffHours, GETDATE())
  AND (LastFull IS NULL OR LastFull < DATEADD(HOUR, -@DiffHours, GETDATE()));

/*----------------------------------------------------- CHECKDB age + VLF count */
/* DBCC DBINFO / DBCC LOGINFO work on every build from 2016 RTM onward. */
IF OBJECT_ID('tempdb..#DbInfo') IS NOT NULL DROP TABLE #DbInfo;
CREATE TABLE #DbInfo (ParentObject nvarchar(255), [Object] nvarchar(255), Field nvarchar(255), [Value] nvarchar(max));
IF OBJECT_ID('tempdb..#LogInfo') IS NOT NULL DROP TABLE #LogInfo;
CREATE TABLE #LogInfo (RecoveryUnitId int, FileId int, FileSize bigint, StartOffset bigint,
                       FSeqNo int, [Status] int, Parity int, CreateLSN numeric(38));
IF OBJECT_ID('tempdb..#DbStats') IS NOT NULL DROP TABLE #DbStats;
CREATE TABLE #DbStats (DbName sysname, LastGood datetime NULL, VlfCount int NULL);

DECLARE @cdb sysname, @q nvarchar(300);
DECLARE cdb CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases
    WHERE database_id <> 2 AND state_desc = 'ONLINE' AND source_database_id IS NULL AND HAS_DBACCESS(name) = 1;
OPEN cdb;
FETCH NEXT FROM cdb INTO @cdb;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @q = N'N''' + REPLACE(@cdb, '''', '''''') + N'''';
    TRUNCATE TABLE #DbInfo;
    TRUNCATE TABLE #LogInfo;
    INSERT #DbStats (DbName) VALUES (@cdb);

    BEGIN TRY
        INSERT #DbInfo EXEC ('DBCC DBINFO(' + @q + ') WITH TABLERESULTS, NO_INFOMSGS');
        UPDATE #DbStats
        SET LastGood = (SELECT MAX(CAST(TRY_CONVERT(datetime2(0), [Value]) AS datetime)) FROM #DbInfo WHERE Field = 'dbi_dbccLastKnownGood')
        WHERE DbName = @cdb;
    END TRY
    BEGIN CATCH
        INSERT #Findings VALUES (4, 'Health check', 'Could not read last CHECKDB date', @cdb, ERROR_MESSAGE(), 'Requires sysadmin.');
    END CATCH;

    BEGIN TRY
        INSERT #LogInfo EXEC ('DBCC LOGINFO(' + @q + ') WITH NO_INFOMSGS');
        UPDATE #DbStats SET VlfCount = (SELECT COUNT(*) FROM #LogInfo) WHERE DbName = @cdb;
    END TRY
    BEGIN CATCH
    END CATCH;
    FETCH NEXT FROM cdb INTO @cdb;
END
CLOSE cdb; DEALLOCATE cdb;

INSERT #Findings
SELECT 2, 'Integrity', 'DBCC CHECKDB not run in 7 days', DbName,
       CONCAT('Last known good: ',
              CASE WHEN LastGood IS NULL OR LastGood <= '1900-01-01' THEN 'NEVER' ELSE CONVERT(varchar(19), LastGood, 120) END),
       'Schedule DBCC CHECKDB weekly (Ola Hallengren DatabaseIntegrityCheck works well).'
FROM #DbStats
WHERE LastGood IS NULL OR LastGood <= '1900-01-01' OR LastGood < DATEADD(DAY, -7, GETDATE());

/*---------------------------------------------------------- DB settings */
INSERT #Findings
SELECT 2, 'Configuration', 'Page verify not CHECKSUM', name,
       CONCAT('page_verify = ', page_verify_option_desc),
       'ALTER DATABASE ... SET PAGE_VERIFY CHECKSUM;'
FROM sys.databases WHERE page_verify_option_desc <> 'CHECKSUM' AND database_id <> 2
UNION ALL
SELECT 2, 'Configuration', 'AUTO_SHRINK on', name, NULL,
       'ALTER DATABASE ... SET AUTO_SHRINK OFF; (causes fragmentation and CPU/IO churn)'
FROM sys.databases WHERE is_auto_shrink_on = 1
UNION ALL
SELECT 3, 'Configuration', 'AUTO_CLOSE on', name, NULL,
       'ALTER DATABASE ... SET AUTO_CLOSE OFF;'
FROM sys.databases WHERE is_auto_close_on = 1
UNION ALL
SELECT 3, 'Configuration', 'AUTO_CREATE/UPDATE_STATISTICS off', name,
       CONCAT('create=', is_auto_create_stats_on, ' update=', is_auto_update_stats_on),
       'Enable unless there is a documented reason not to.'
FROM sys.databases WHERE (is_auto_create_stats_on = 0 OR is_auto_update_stats_on = 0) AND database_id > 4
UNION ALL
SELECT 2, 'Security', 'TRUSTWORTHY on (user DB)', name,
       CONCAT('Owner: ', SUSER_SNAME(owner_sid)),
       'Turn TRUSTWORTHY OFF unless required; a sysadmin-owned trustworthy DB is a privilege-escalation path.'
FROM sys.databases WHERE is_trustworthy_on = 1 AND database_id > 4
UNION ALL
SELECT 4, 'Configuration', 'Database owner not sa', name,
       CONCAT('Owner: ', ISNULL(SUSER_SNAME(owner_sid), '<orphaned SID>')),
       'Consider ALTER AUTHORIZATION ON DATABASE::[db] TO sa; avoids issues when that login is removed.'
FROM sys.databases WHERE owner_sid <> 0x01 AND database_id > 4
UNION ALL
SELECT 4, 'Configuration', 'Old compatibility level', name,
       CONCAT('compat ', compatibility_level, ' vs server ',
              (SELECT compatibility_level FROM sys.databases WHERE name = 'master')),
       'Test and raise compatibility level (enable Query Store first to catch regressions).'
FROM sys.databases
WHERE database_id > 4
  AND compatibility_level < (SELECT compatibility_level FROM sys.databases WHERE name = 'master');

/*------------------------------------------------------- Availability Groups */
/* Only when Always On is enabled - on a standalone server every database would match. */
IF CAST(SERVERPROPERTY('IsHadrEnabled') AS int) = 1
    INSERT #Findings
    SELECT 3, 'Availability', 'Database not in an Availability Group', name,
           CONCAT('Recovery: ', recovery_model_desc, ' | created ', CONVERT(varchar(19), create_date, 120)),
           'Always On is enabled but this database is not protected by it. Add it to an AG (needs FULL recovery + a full backup) or confirm it is intentionally excluded.'
    FROM sys.databases
    WHERE database_id > 4
      AND replica_id IS NULL
      AND source_database_id IS NULL
      AND state_desc = 'ONLINE'
      AND name NOT IN ('SSISDB', 'distribution', 'ReportServerTempDB');

/* AG health: group, replica and database state */
IF CAST(SERVERPROPERTY('IsHadrEnabled') AS int) = 1
BEGIN
    -- Group not healthy (shown on the primary)
    INSERT #Findings
    SELECT CASE gs.synchronization_health WHEN 0 THEN 1 ELSE 2 END,
           'Availability', 'Availability Group not healthy', NULL,
           CONCAT(ag.name, ' | health: ', gs.synchronization_health_desc,
                  ' | primary: ', ISNULL(gs.primary_replica, '<none>'),
                  ' | recovery health: ', ISNULL(gs.primary_recovery_health_desc, 'n/a')),
           'Check the AG dashboard in SSMS and the cluster log.'
    FROM sys.availability_groups ag
    JOIN sys.dm_hadr_availability_group_states gs ON gs.group_id = ag.group_id
    WHERE gs.synchronization_health <> 2;

    -- Replica disconnected, not healthy, or in RESOLVING role
    INSERT #Findings
    SELECT CASE WHEN rs.connected_state = 0 OR rs.role = 0 OR rs.synchronization_health = 0 THEN 1 ELSE 2 END,
           'Availability', 'AG replica has issues', NULL,
           CONCAT(ag.name, ' / ', ar.replica_server_name,
                  ' | role: ', ISNULL(rs.role_desc, '?'),
                  ' | connected: ', ISNULL(rs.connected_state_desc, '?'),
                  ' | health: ', ISNULL(rs.synchronization_health_desc, '?'),
                  ' | mode: ', ar.availability_mode_desc,
                  ISNULL(' | last error: ' + CAST(rs.last_connect_error_number AS varchar(10)) + ' ' + rs.last_connect_error_description, '')),
           'Check the endpoint, network and service on that replica; see the cluster log.'
    FROM sys.availability_groups ag
    JOIN sys.availability_replicas ar ON ar.group_id = ag.group_id
    JOIN sys.dm_hadr_availability_replica_states rs ON rs.replica_id = ar.replica_id
    WHERE rs.connected_state = 0 OR rs.role = 0 OR rs.synchronization_health <> 2;

    -- Database suspended / not synchronizing / large queues
    INSERT #Findings
    SELECT CASE WHEN drs.is_suspended = 1 OR drs.synchronization_health = 0 THEN 1 ELSE 2 END,
           'Availability', 'AG database has issues', DB_NAME(drs.database_id),
           CONCAT(ag.name, ' / ', ar.replica_server_name,
                  ' | state: ', drs.synchronization_state_desc,
                  ' | health: ', drs.synchronization_health_desc,
                  CASE WHEN drs.is_suspended = 1 THEN CONCAT(' | SUSPENDED (', drs.suspend_reason_desc, ')') ELSE '' END,
                  ' | send queue: ', ISNULL(drs.log_send_queue_size, 0) / 1024, ' MB',
                  ' | redo queue: ', ISNULL(drs.redo_queue_size, 0) / 1024, ' MB',
                  ' | last commit: ', ISNULL(CONVERT(varchar(19), drs.last_commit_time, 120), 'n/a')),
           CASE WHEN drs.is_suspended = 1
                THEN 'Data movement is suspended - fix the cause, then ALTER DATABASE ... SET HADR RESUME;'
                ELSE 'Replica is falling behind - check network throughput and redo on the secondary.' END
    FROM sys.dm_hadr_database_replica_states drs
    JOIN sys.availability_replicas ar ON ar.replica_id = drs.replica_id
    JOIN sys.availability_groups ag ON ag.group_id = drs.group_id
    WHERE drs.is_suspended = 1
       OR drs.synchronization_health <> 2
       OR ISNULL(drs.log_send_queue_size, 0) > 1048576     -- > 1 GB (KB)
       OR ISNULL(drs.redo_queue_size, 0)     > 1048576;
END

/* Failover cluster: a node down means no failover target */
IF CAST(SERVERPROPERTY('IsClustered') AS int) = 1 OR CAST(SERVERPROPERTY('IsHadrEnabled') AS int) = 1
    INSERT #Findings
    SELECT 2, 'Availability', 'Cluster node not up', NULL,
           CONCAT(NodeName, ' | status: ', status_description),
           'Bring the node back online; until then there is no failover target.'
    FROM sys.dm_os_cluster_nodes
    WHERE status <> 0;   -- 0 = up

/*------------------------------------------------------------- File growth */
IF OBJECT_ID('tempdb..#Files') IS NOT NULL DROP TABLE #Files;
SELECT DB_NAME(database_id) AS DbName, name, type_desc, physical_name,
       size * 8 / 1024 AS SizeMB, growth, is_percent_growth, max_size
INTO #Files
FROM sys.master_files;

INSERT #Findings
SELECT 3, 'Storage', 'Percent autogrowth', DbName,
       CONCAT(name, ' (', type_desc, ') grows by ', growth, '%, size ', SizeMB, ' MB'),
       'Use a fixed MB growth (e.g. 256-1024 MB data, 256-512 MB log).'
FROM #Files WHERE is_percent_growth = 1 AND growth > 0
UNION ALL
SELECT 3, 'Storage', 'Tiny fixed autogrowth (<= 1 MB)', DbName,
       CONCAT(name, ' grows by ', growth * 8 / 1024, ' MB'),
       'Increase growth increment to avoid many small growth events / VLFs.'
FROM #Files WHERE is_percent_growth = 0 AND growth > 0 AND growth * 8 / 1024 <= 1
UNION ALL
SELECT 2, 'Storage', 'Autogrowth disabled', DbName,
       CONCAT(name, ' (', type_desc, ') size ', SizeMB, ' MB'),
       'Confirm file has headroom, or enable fixed-size growth.'
FROM #Files WHERE growth = 0;

/*------------------------------------------------------------ Disk space */
INSERT #Findings
SELECT DISTINCT
       CASE WHEN vs.available_bytes * 100.0 / vs.total_bytes < 5 THEN 1 ELSE 2 END,
       'Storage', 'Low free disk space', NULL,
       CONCAT(vs.volume_mount_point, ' ', CAST(vs.available_bytes / 1073741824.0 AS decimal(12,1)), ' GB free of ',
              CAST(vs.total_bytes / 1073741824.0 AS decimal(12,1)), ' GB (',
              CAST(vs.available_bytes * 100.0 / vs.total_bytes AS decimal(5,1)), '%)'),
       'Free space or grow the volume before autogrowth fails.'
FROM sys.master_files mf
CROSS APPLY sys.dm_os_volume_stats(mf.database_id, mf.file_id) vs
WHERE vs.available_bytes * 100.0 / vs.total_bytes < 15;

/*---------------------------------------------------------------- VLFs */
INSERT #Findings
SELECT CASE WHEN VlfCount > 1000 THEN 2 ELSE 3 END,
       'Storage', 'High VLF count', DbName,
       CONCAT(VlfCount, ' VLFs'),
       'Shrink the log to minimum then regrow in large fixed chunks.'
FROM #DbStats
WHERE VlfCount > 300;

/*---------------------------------------------------------------- Log reuse */
INSERT #Findings
SELECT 3, 'Storage', 'Log cannot be reused', name,
       CONCAT('log_reuse_wait_desc = ', log_reuse_wait_desc),
       'LOG_BACKUP: take log backups. ACTIVE_TRANSACTION: find open tran. REPLICATION/AVAILABILITY_REPLICA: check the pipeline.'
FROM sys.databases
WHERE log_reuse_wait_desc NOT IN ('NOTHING', 'CHECKPOINT', 'LOG_SCAN', 'OLDEST_PAGE');

/*--------------------------------------------------------------- TempDB */
DECLARE @cpu int = (SELECT cpu_count FROM sys.dm_os_sys_info);
DECLARE @tdbFiles int = (SELECT COUNT(*) FROM sys.master_files WHERE database_id = 2 AND type_desc = 'ROWS');

IF @tdbFiles < CASE WHEN @cpu > 8 THEN 8 ELSE @cpu END
    INSERT #Findings VALUES (3, 'TempDB', 'Too few tempdb data files', 'tempdb',
        CONCAT(@tdbFiles, ' data file(s), ', @cpu, ' logical CPUs'),
        'Use one data file per core up to 8, all equal size and growth.');

IF (SELECT COUNT(DISTINCT CONCAT(size, '|', growth, '|', is_percent_growth))
    FROM sys.master_files WHERE database_id = 2 AND type_desc = 'ROWS') > 1
    INSERT #Findings VALUES (3, 'TempDB', 'tempdb data files uneven', 'tempdb',
        'Data files differ in size or growth settings.',
        'Make all tempdb data files identical so proportional fill works.');

/* tempdb allocation contention right now: sessions waiting on PAGELATCH for tempdb
   allocation pages (resource "2:file:page"; PFS = page 1 or every 8088, GAM = 2, SGAM = 3). */
INSERT #Findings
SELECT CASE WHEN COUNT(*) >= 10 THEN 2 ELSE 3 END,
       'TempDB', 'tempdb contention right now', 'tempdb',
       CONCAT(COUNT(*), ' session(s) waiting on ', MIN(wait_type), ' for tempdb pages, longest ',
              MAX(wait_duration_ms), ' ms | e.g. ', MIN(resource_description)),
       'Add tempdb data files (one per core up to 8, equal size). On 2019+ consider memory-optimized tempdb metadata.'
FROM sys.dm_os_waiting_tasks
WHERE wait_type LIKE 'PAGELATCH%'
  AND resource_description LIKE '2:%'
HAVING COUNT(*) > 0;

/*---------------------------------------------------- Instance configuration */
DECLARE @maxMem bigint = (SELECT CAST(value_in_use AS bigint) FROM sys.configurations WHERE name = 'max server memory (MB)');
DECLARE @physMB bigint = (SELECT physical_memory_kb / 1024 FROM sys.dm_os_sys_info);

IF @maxMem >= 2147483647
    INSERT #Findings VALUES (2, 'Configuration', 'Max server memory is default', NULL,
        CONCAT('max server memory = unlimited, physical RAM = ', @physMB, ' MB'),
        'Set max server memory to leave room for the OS (roughly RAM - 10-20%, min 4 GB free).');
ELSE IF @maxMem > @physMB * 0.95
    INSERT #Findings VALUES (2, 'Configuration', 'Max server memory too close to physical RAM', NULL,
        CONCAT('max = ', @maxMem, ' MB, physical = ', @physMB, ' MB'),
        'Leave headroom for the OS and other processes.');

INSERT #Findings
SELECT 3, 'Configuration', 'MAXDOP = 0 (unlimited)', NULL,
       CONCAT('Logical CPUs: ', @cpu),
       'Set MAXDOP to cores per NUMA node, max 8.'
FROM sys.configurations WHERE name = 'max degree of parallelism' AND value_in_use = 0 AND @cpu > 1
UNION ALL
SELECT 3, 'Configuration', 'Cost threshold for parallelism = 5 (default)', NULL, NULL,
       'Raise to ~50 and tune from there.'
FROM sys.configurations WHERE name = 'cost threshold for parallelism' AND value_in_use = 5
UNION ALL
SELECT 4, 'Configuration', 'Optimize for ad hoc workloads off', NULL, NULL,
       'Usually safe to enable; reduces plan cache bloat from single-use plans.'
FROM sys.configurations WHERE name = 'optimize for ad hoc workloads' AND value_in_use = 0
UNION ALL
SELECT 4, 'Configuration', 'Backup compression default off', NULL, NULL,
       'Enable backup compression default unless CPU constrained.'
FROM sys.configurations WHERE name = 'backup compression default' AND value_in_use = 0
UNION ALL
SELECT 2, 'Security', 'xp_cmdshell enabled', NULL, NULL,
       'Disable unless explicitly required.'
FROM sys.configurations WHERE name = 'xp_cmdshell' AND value_in_use = 1
UNION ALL
SELECT 3, 'Configuration', 'Priority boost enabled', NULL, NULL,
       'Disable; it can starve the OS.'
FROM sys.configurations WHERE name = 'priority boost' AND value_in_use = 1;

/*-------------------------------------------------------------- Security */
INSERT #Findings
SELECT 3, 'Security', 'sa login enabled', NULL, NULL,
       'Disable or rename sa if SQL authentication is not required for it.'
FROM sys.server_principals WHERE sid = 0x01 AND is_disabled = 0
UNION ALL
SELECT 4, 'Security', 'sysadmin member', NULL,
       CONCAT(p.name, ' (', p.type_desc, CASE WHEN p.is_disabled = 1 THEN ', disabled' ELSE '' END, ')'),
       'Review: keep sysadmin membership to the minimum.'
FROM sys.server_role_members rm
JOIN sys.server_principals r ON r.principal_id = rm.role_principal_id AND r.name = 'sysadmin'
JOIN sys.server_principals p ON p.principal_id = rm.member_principal_id
WHERE p.name NOT LIKE 'NT SERVICE\%' AND p.sid <> 0x01
UNION ALL
SELECT 2, 'Security', 'SQL login with blank or same-as-name password', NULL, name,
       'Change password immediately.'
FROM sys.sql_logins
WHERE PWDCOMPARE('', password_hash) = 1 OR PWDCOMPARE(name, password_hash) = 1
UNION ALL
SELECT 4, 'Security', 'SQL login without password policy', NULL, name,
       'ALTER LOGIN ... WITH CHECK_POLICY = ON;'
FROM sys.sql_logins WHERE is_policy_checked = 0 AND is_disabled = 0 AND name NOT LIKE '##%';

/*---------------------------------------------------- Per-database checks */
DECLARE @db sysname, @sql nvarchar(max);
DECLARE dbs CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases
    WHERE database_id > 4 AND state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1
      AND source_database_id IS NULL AND is_read_only = 0;
OPEN dbs;
FETCH NEXT FROM dbs INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @sql = N'USE ' + QUOTENAME(@db) + N';
    -- Orphaned users
    INSERT #Findings
    SELECT 3, ''Security'', ''Orphaned database user'', DB_NAME(), dp.name,
           ''Remap with ALTER USER ... WITH LOGIN = ... or drop the user.''
    FROM sys.database_principals dp
    LEFT JOIN sys.server_principals sp ON sp.sid = dp.sid
    WHERE dp.type = ''S'' AND sp.sid IS NULL   -- Windows users may get in via a group login, so only SQL users
      AND dp.authentication_type_desc = ''INSTANCE''
      AND dp.name NOT IN (''dbo'',''guest'',''INFORMATION_SCHEMA'',''sys'');

    -- Untrusted / disabled FKs and check constraints
    INSERT #Findings
    SELECT 3, ''Integrity'', ''Untrusted or disabled constraint'', DB_NAME(),
           CONCAT(OBJECT_SCHEMA_NAME(parent_object_id), ''.'', OBJECT_NAME(parent_object_id), '' -> '', name,
                  CASE WHEN is_disabled = 1 THEN '' (disabled)'' ELSE '' (not trusted)'' END),
           ''ALTER TABLE ... WITH CHECK CHECK CONSTRAINT ...; untrusted constraints are ignored by the optimizer.''
    FROM (SELECT name, parent_object_id, is_disabled, is_not_trusted FROM sys.foreign_keys
          UNION ALL
          SELECT name, parent_object_id, is_disabled, is_not_trusted FROM sys.check_constraints) c
    WHERE (c.is_not_trusted = 1 OR c.is_disabled = 1)
      AND OBJECTPROPERTY(c.parent_object_id, ''IsMSShipped'') = 0;

    -- Query Store off
    IF NOT EXISTS (SELECT 1 FROM sys.database_query_store_options WHERE actual_state_desc IN (''READ_WRITE'',''READ_ONLY''))
        INSERT #Findings VALUES (4, ''Performance'', ''Query Store off'', DB_NAME(), NULL,
            ''ALTER DATABASE CURRENT SET QUERY_STORE = ON; invaluable for plan regressions.'');

    -- Out-of-date statistics: tables over 10,000 rows with 20%+ of rows changed since the last update
    IF OBJECT_ID(''tempdb..#Stats'') IS NOT NULL DROP TABLE #Stats;
    SELECT CONCAT(OBJECT_SCHEMA_NAME(st.object_id), ''.'', OBJECT_NAME(st.object_id), ''.'', st.name) AS StatName,
           sp.last_updated, sp.rows, sp.modification_counter,
           100.0 * sp.modification_counter / NULLIF(sp.rows, 0) AS ChangedPct
    INTO #Stats
    FROM sys.stats st
    CROSS APPLY sys.dm_db_stats_properties(st.object_id, st.stats_id) sp
    WHERE OBJECTPROPERTY(st.object_id, ''IsMSShipped'') = 0
      AND sp.rows >= 10000
      AND sp.modification_counter >= sp.rows * 0.20;

    INSERT #Findings
    SELECT 3, ''Performance'', ''Statistics out of date (20%+ rows changed)'', DB_NAME(),
           CONCAT(COUNT(*), '' statistic(s) | worst: '',
                  STUFF((SELECT TOP (5) CONCAT('', '', x.StatName, '' '', CAST(x.ChangedPct AS int), ''% changed, updated '',
                                               ISNULL(CONVERT(varchar(10), x.last_updated, 120), ''never''))
                         FROM #Stats x ORDER BY x.modification_counter DESC
                         FOR XML PATH(''''), TYPE).value(''.'', ''nvarchar(max)''), 1, 2, '''')),
           ''Schedule a statistics update job (Ola Hallengren IndexOptimize with @UpdateStatistics = ''''ALL''''), or UPDATE STATISTICS on these tables.''
    FROM #Stats
    HAVING COUNT(*) > 0;';

    -- Index fragmentation (optional - reads index pages, so it is the slowest check)
    IF @CheckFragmentation = 1
        SET @sql += N'
    IF OBJECT_ID(''tempdb..#Frag'') IS NOT NULL DROP TABLE #Frag;
    SELECT CONCAT(OBJECT_SCHEMA_NAME(ps.object_id), ''.'', OBJECT_NAME(ps.object_id), ''.'', i.name) AS IndexName,
           ps.avg_fragmentation_in_percent AS FragPct, ps.page_count
    INTO #Frag
    FROM sys.dm_db_index_physical_stats(DB_ID(), NULL, NULL, NULL, ''LIMITED'') ps
    JOIN sys.indexes i ON i.object_id = ps.object_id AND i.index_id = ps.index_id
    WHERE ps.index_id > 0 AND ps.alloc_unit_type_desc = ''IN_ROW_DATA''
      AND ps.page_count >= 1000
      AND ps.avg_fragmentation_in_percent >= 30
      AND OBJECTPROPERTY(ps.object_id, ''IsMSShipped'') = 0;

    INSERT #Findings
    SELECT 4, ''Performance'', ''Fragmented indexes (30%+)'', DB_NAME(),
           CONCAT(COUNT(*), '' index(es) | worst: '',
                  STUFF((SELECT TOP (5) CONCAT('', '', f.IndexName, '' '', CAST(f.FragPct AS int), ''% ('', f.page_count / 128, '' MB)'')
                         FROM #Frag f ORDER BY f.FragPct * f.page_count DESC
                         FOR XML PATH(''''), TYPE).value(''.'', ''nvarchar(max)''), 1, 2, '''')),
           ''Rebuild or reorganize in a maintenance window (Ola Hallengren IndexOptimize). Usually a low priority on SSD storage - update statistics matters more.''
    FROM #Frag
    HAVING COUNT(*) > 0;
';

    BEGIN TRY
        EXEC sys.sp_executesql @sql;
    END TRY
    BEGIN CATCH
        INSERT #Findings VALUES (4, 'Health check', 'Per-database check failed', @db, ERROR_MESSAGE(), NULL);
    END CATCH;

    FETCH NEXT FROM dbs INTO @db;
END
CLOSE dbs; DEALLOCATE dbs;

/*------------------------------------------------------------ SQL Agent jobs */
INSERT #Findings
SELECT 4, 'Agent', 'Enabled jobs with no failure notification', NULL,
       CONCAT(COUNT(*), ' job(s): ',
              LEFT(STUFF((SELECT ', ' + x.name FROM msdb.dbo.sysjobs x
                          WHERE x.enabled = 1 AND x.notify_level_email = 0
                          ORDER BY x.name FOR XML PATH(''), TYPE).value('.', 'nvarchar(max)'), 1, 2, ''), 1500)),
       'Add an operator e-mail on failure so failures are not silent.'
FROM msdb.dbo.sysjobs j
WHERE j.enabled = 1 AND j.notify_level_email = 0
HAVING COUNT(*) > 0;

IF NOT EXISTS (SELECT 1 FROM sys.dm_server_services WHERE servicename LIKE 'SQL Server Agent%' AND status_desc = 'Running')
   AND CAST(SERVERPROPERTY('EngineEdition') AS int) <> 4   -- Express has no Agent
    INSERT #Findings VALUES (1, 'Agent', 'SQL Server Agent not running', NULL, NULL,
        'Start the Agent service and set it to Automatic - backups/maintenance jobs are not running.');

IF NOT EXISTS (SELECT 1 FROM msdb.dbo.sysalerts WHERE severity BETWEEN 19 AND 25)
    INSERT #Findings VALUES (3, 'Agent', 'No alerts for severity 19-25', NULL, NULL,
        'Create Agent alerts for sev 19-25 and error numbers 823, 824, 825.');

/*------------------------------------------------------------- Live activity */
INSERT #Findings
SELECT 2, 'Performance', 'Blocking right now', DB_NAME(r.database_id),
       CONCAT('Session ', r.session_id, ' blocked by ', r.blocking_session_id,
              ' for ', r.wait_time / 1000, 's, wait ', r.wait_type),
       'Investigate the head blocker (sp_WhoIsActive).'
FROM sys.dm_exec_requests r
WHERE r.blocking_session_id <> 0 AND r.wait_time > 30000;

INSERT #Findings
SELECT 2, 'Performance', 'Long-running open transaction', DB_NAME(dt.database_id),
       CONCAT('Session ', st.session_id, ' open since ', CONVERT(varchar(19), at.transaction_begin_time, 120),
              ' (', DATEDIFF(MINUTE, at.transaction_begin_time, SYSDATETIME()), ' min), login ', s.login_name,
              ', host ', s.host_name, ', program ', s.program_name),
       'Confirm with the owner; long transactions block log truncation and cause blocking.'
FROM sys.dm_tran_active_transactions at
JOIN sys.dm_tran_session_transactions st ON st.transaction_id = at.transaction_id
JOIN sys.dm_tran_database_transactions dt ON dt.transaction_id = at.transaction_id
JOIN sys.dm_exec_sessions s ON s.session_id = st.session_id
WHERE at.transaction_begin_time < DATEADD(MINUTE, -30, SYSDATETIME())
  AND dt.database_id > 4;

/*---------------------------------------------------------- Performance */
/* CPU pressure: signal wait = time a task waited for a CPU after its resource was ready */
INSERT #Findings
SELECT CASE WHEN SignalPct >= 25 THEN 2 ELSE 3 END,
       'Performance', 'CPU pressure (signal waits)', NULL,
       CONCAT(CAST(SignalPct AS decimal(5,1)), '% of wait time is waiting for CPU (since startup)'),
       'Find the top CPU queries (listed below) and tune them, or add CPU.'
FROM (SELECT 100.0 * SUM(signal_wait_time_ms) / NULLIF(SUM(wait_time_ms), 0) AS SignalPct
      FROM sys.dm_os_wait_stats) w
WHERE SignalPct >= 15;

/* Memory pressure */
INSERT #Findings
SELECT 2, 'Performance', 'Windows reports low memory', NULL,
       CONCAT(system_memory_state_desc, ' | available ', available_physical_memory_kb / 1024, ' MB of ',
              total_physical_memory_kb / 1024, ' MB'),
       'Lower max server memory or add RAM; check for other processes on the server.'
FROM sys.dm_os_sys_memory
WHERE system_high_memory_signal_state = 0 AND system_low_memory_signal_state = 1;

INSERT #Findings
SELECT 2, 'Performance', 'Queries waiting for memory grants', NULL,
       CONCAT(COUNT(*), ' quer(ies) waiting, ', SUM(requested_memory_kb) / 1024, ' MB requested'),
       'Large sorts/hashes - look for missing indexes or bad estimates on those queries.'
FROM sys.dm_exec_query_memory_grants
WHERE grant_time IS NULL
HAVING COUNT(*) > 0;

/* Deadlocks since startup */
INSERT #Findings
SELECT CASE WHEN cntr_value >= 100 THEN 2 ELSE 3 END,
       'Performance', 'Deadlocks since startup', NULL,
       CONCAT(cntr_value, ' deadlocks since ', (SELECT CONVERT(varchar(19), sqlserver_start_time, 120) FROM sys.dm_os_sys_info)),
       'Get the deadlock graphs from the system_health Extended Events session.'
FROM sys.dm_os_performance_counters
WHERE counter_name = 'Number of Deadlocks/sec' AND instance_name = '_Total'
  AND cntr_value > 0;

/* Queries running longer than 5 minutes right now */
INSERT #Findings
SELECT 3, 'Performance', 'Long-running query right now', DB_NAME(r.database_id),
       CONCAT('Session ', r.session_id, ' running ', r.total_elapsed_time / 60000, ' min, ',
              s.login_name, ' from ', s.host_name, ', wait ', ISNULL(r.wait_type, 'none'), ' | ',
              LEFT(REPLACE(REPLACE(t.text, CHAR(13), ' '), CHAR(10), ' '), 300)),
       'Confirm it is expected; otherwise check its plan and blocking.'
FROM sys.dm_exec_requests r
JOIN sys.dm_exec_sessions s ON s.session_id = r.session_id
OUTER APPLY sys.dm_exec_sql_text(r.sql_handle) t
WHERE s.is_user_process = 1
  AND r.session_id <> @@SPID
  AND r.total_elapsed_time > 300000
  AND r.command NOT LIKE 'BACKUP%' AND r.command NOT LIKE 'RESTORE%' AND r.command NOT LIKE 'DBCC%' AND r.command <> 'WAITFOR';

/* Top 5 queries by total CPU (plan cache, since the plan was cached) */
INSERT #Findings
SELECT 4, 'Performance', 'Top CPU query', DB_NAME(CAST(pa.value AS int)),
       CONCAT(qs.total_worker_time / 1000000, ' s CPU total, ', qs.execution_count, ' runs, ',
              qs.total_worker_time / NULLIF(qs.execution_count, 0) / 1000, ' ms avg, ',
              qs.total_logical_reads / NULLIF(qs.execution_count, 0), ' reads avg | ',
              LEFT(REPLACE(REPLACE(SUBSTRING(t.text, qs.statement_start_offset / 2 + 1,
                   (CASE WHEN qs.statement_end_offset = -1 THEN DATALENGTH(t.text) ELSE qs.statement_end_offset END
                    - qs.statement_start_offset) / 2 + 1), CHAR(13), ' '), CHAR(10), ' '), 300)),
       'Tuning candidate - review the plan for scans, missing indexes and bad estimates.'
FROM (SELECT TOP (5) * FROM sys.dm_exec_query_stats ORDER BY total_worker_time DESC) qs
CROSS APPLY sys.dm_exec_sql_text(qs.sql_handle) t
OUTER APPLY (SELECT value FROM sys.dm_exec_plan_attributes(qs.plan_handle) WHERE attribute = 'dbid') pa;

/* Top 10 missing indexes suggested by the optimizer (fast DMV read, since startup) */
INSERT #Findings
SELECT TOP (10) 4, 'Performance', 'Missing index', DB_NAME(d.database_id),
       CONCAT(d.statement,
              ' | equality: ',   ISNULL(d.equality_columns, '-'),
              ' | inequality: ', ISNULL(d.inequality_columns, '-'),
              ' | include: ',    ISNULL(d.included_columns, '-'),
              ' | ', s.user_seeks + s.user_scans, ' uses, ', CAST(s.avg_user_impact AS int), '% est. improvement'),
       'Review before creating - combine with existing indexes on the table rather than adding every suggestion.'
FROM sys.dm_db_missing_index_details d
JOIN sys.dm_db_missing_index_groups g ON g.index_handle = d.index_handle
JOIN sys.dm_db_missing_index_group_stats s ON s.group_handle = g.index_group_handle
WHERE d.database_id > 4
  AND s.user_seeks + s.user_scans >= 100
ORDER BY s.avg_total_user_cost * s.avg_user_impact * (s.user_seeks + s.user_scans) DESC;

/*---------------------------------------------------------- I/O latency */
INSERT #Findings
SELECT 3, 'Storage', 'Slow file I/O', DB_NAME(vfs.database_id),
       CONCAT(mf.physical_name,
              ' read ', vfs.io_stall_read_ms / NULLIF(vfs.num_of_reads, 0), ' ms avg, write ',
              vfs.io_stall_write_ms / NULLIF(vfs.num_of_writes, 0), ' ms avg'),
       'Data files > 20 ms / log files > 5-10 ms average suggests storage issues.'
FROM sys.dm_io_virtual_file_stats(NULL, NULL) vfs
JOIN sys.master_files mf ON mf.database_id = vfs.database_id AND mf.file_id = vfs.file_id
WHERE (vfs.num_of_reads > 1000  AND vfs.io_stall_read_ms  / NULLIF(vfs.num_of_reads, 0)  > 20)
   OR (vfs.num_of_writes > 1000 AND vfs.io_stall_write_ms / NULLIF(vfs.num_of_writes, 0) > CASE WHEN mf.type_desc = 'LOG' THEN 10 ELSE 20 END);

/*================================================================ Logs */
/*  Reads every SQL Server error log file written in the last @LogDays days,
    the current SQL Agent log, and Agent job step failure messages.       */
DECLARE @Since datetime = DATEADD(DAY, -@LogDays, GETDATE());

IF OBJECT_ID('tempdb..#ErrLog') IS NOT NULL DROP TABLE #ErrLog;
CREATE TABLE #ErrLog (RowId int IDENTITY PRIMARY KEY, FileNo int NULL, LogDate datetime, ProcessInfo nvarchar(100), LogText nvarchar(max));

IF OBJECT_ID('tempdb..#LogFiles') IS NOT NULL DROP TABLE #LogFiles;
CREATE TABLE #LogFiles (ArchiveNo int, LastWrite nvarchar(50), SizeBytes bigint);  -- date text is locale-formatted

BEGIN TRY
    INSERT #LogFiles EXEC sys.xp_enumerrorlogs 1;

    DECLARE @f int;
    DECLARE lf CURSOR LOCAL FAST_FORWARD FOR
        SELECT ArchiveNo FROM #LogFiles WHERE ArchiveNo = 0 OR ISNULL(TRY_CONVERT(datetime, LastWrite), GETDATE()) >= @Since ORDER BY ArchiveNo;
    OPEN lf;
    FETCH NEXT FROM lf INTO @f;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        INSERT #ErrLog (LogDate, ProcessInfo, LogText) EXEC sys.xp_readerrorlog @f, 1;
        UPDATE #ErrLog SET FileNo = @f WHERE FileNo IS NULL;
        FETCH NEXT FROM lf INTO @f;
    END
    CLOSE lf; DEALLOCATE lf;

    DELETE #ErrLog WHERE LogDate < @Since;

    /* Numbered errors, severity 16+. The message text is on the row that follows
       "Error: N, Severity: S, State: X." for the same spid and timestamp.       */
    ;WITH e AS
    (
        SELECT h.LogDate,
               TRY_CAST(SUBSTRING(h.LogText, 8, CASE WHEN CHARINDEX(',', h.LogText) > 8 THEN CHARINDEX(',', h.LogText) - 8 ELSE 0 END) AS int) AS ErrNo,
               TRY_CAST(SUBSTRING(h.LogText, CHARINDEX('Severity: ', h.LogText) + 10, 2) AS int) AS Sev,
               m.LogText AS Msg
        FROM #ErrLog h
        OUTER APPLY (SELECT TOP (1) n.LogText FROM #ErrLog n
                     WHERE n.RowId > h.RowId AND n.FileNo = h.FileNo
                       AND n.ProcessInfo = h.ProcessInfo AND n.LogDate = h.LogDate
                     ORDER BY n.RowId) m
        WHERE h.LogText LIKE 'Error: %, Severity: %'
    )
    INSERT #Findings
    SELECT CASE WHEN MAX(Sev) >= 20 OR ErrNo IN (823, 824, 825, 829, 832) THEN 1
                WHEN MAX(Sev) >= 17 THEN 2 ELSE 3 END,
           'Error log', CONCAT('Error ', ErrNo, ' (severity ', MAX(Sev), ')'), NULL,
           CONCAT(COUNT(*), 'x between ', CONVERT(varchar(19), MIN(LogDate), 120), ' and ',
                  CONVERT(varchar(19), MAX(LogDate), 120), ' | ', LEFT(MAX(Msg), 600)),
           CASE WHEN ErrNo IN (823, 824, 825, 829, 832) THEN 'I/O or corruption error: run DBCC CHECKDB and check storage now.'
                WHEN ErrNo = 1205 THEN 'Deadlocks - capture graphs from the system_health XE session.'
                WHEN ErrNo IN (9002, 1105) THEN 'Log/data file full - check growth settings and disk space.'
                WHEN ErrNo IN (701, 802, 8645) THEN 'Memory pressure - check max server memory and large grants.'
                WHEN ErrNo IN (17883, 17884) THEN 'Non-yielding scheduler - check CU level and CPU/driver issues.'
                ELSE 'Look up the error number and investigate.' END
    FROM e
    WHERE Sev >= 16 AND ErrNo <> 18456   -- login failures reported separately below
    GROUP BY ErrNo;

    /* Known bad messages that are not "Error: N" rows */
    INSERT #Findings
    SELECT p.Priority, 'Error log', p.CheckName, NULL,
           CONCAT(COUNT(*), 'x, last ', CONVERT(varchar(19), MAX(l.LogDate), 120), ' | ', LEFT(MAX(l.LogText), 600)),
           p.Recommendation
    FROM #ErrLog l
    JOIN (VALUES
        (1, '%stack dump%',                                 'Stack dump',                     'Collect the dump files from the LOG folder; check CU fixes / open a support case.'),
        (2, '%I/O requests taking longer than 15 seconds%', 'Stalled I/O (15 sec+)',          'Storage is intermittently stalling - escalate to storage/VM team.'),
        (2, '%non-yielding%',                               'Non-yielding scheduler',         'Check CU level, antivirus exclusions, CPU/driver issues.'),
        (2, '%process memory has been paged out%',          'SQL memory paged out',           'Grant Lock Pages in Memory and lower max server memory.'),
        (2, '%deadlocked on lock%',                         'Deadlock',                       'Capture graphs from the system_health XE session.'),
        (2, '%FlushCache: cleaned up%',                     'Slow checkpoint (FlushCache)',   'Writes are slow - check storage latency.'),
        (2, '%The transaction log for database%is full%',   'Transaction log full',           'Take log backups / fix growth or disk space.'),
        (2, '%Could not allocate space for object%',        'Data file full',                 'Grow the file or free disk space.'),
        (2, '%RESOLVING_NORMAL%',                           'Availability Group resolving',   'AG lost quorum / connectivity - check cluster log and network.'),
        (3, '%autogrow of file%',                           'Autogrow timed out / cancelled', 'Use smaller fixed growth or enable instant file initialization.'),
        (3, '%BACKUP failed%',                              'Backup failed',                  'Check the backup job output and target path.'),
        (3, '%DBCC CHECKDB%found [1-9]% errors%',           'CHECKDB found errors',           'Corruption: act on the CHECKDB output - restore or repair.'),
        (3, '%could not register the Service Principal Name%', 'SPN not registered',          'Register SPNs so Kerberos works.')
    ) p(Priority, Pattern, CheckName, Recommendation)
      ON l.LogText LIKE p.Pattern
    GROUP BY p.Priority, p.CheckName, p.Recommendation;

    /* Failed logins by client IP: "Login failed for user 'x'. Reason: ... [CLIENT: 10.1.2.3]"
       Many failures, or many different user names from one IP, suggests password
       spraying / brute force rather than one app with a stale password.          */
    IF OBJECT_ID('tempdb..#LoginFail') IS NOT NULL DROP TABLE #LoginFail;
    SELECT l.LogDate,
           CASE WHEN c.p > 0 AND e.p > c.p THEN SUBSTRING(l.LogText, c.p + 9, e.p - c.p - 9) ELSE '<unknown>' END AS ClientIP,
           CASE WHEN u.p > 0 AND q.p > u.p THEN SUBSTRING(l.LogText, u.p + 10, q.p - u.p - 10) ELSE '<unknown>' END AS UserName
    INTO #LoginFail
    FROM #ErrLog l
    CROSS APPLY (SELECT CHARINDEX('[CLIENT: ', l.LogText) AS p) c
    CROSS APPLY (SELECT CHARINDEX(']', l.LogText, c.p + 1) AS p) e
    CROSS APPLY (SELECT CHARINDEX('for user ''', l.LogText) AS p) u
    CROSS APPLY (SELECT CHARINDEX('''', l.LogText, u.p + 10) AS p) q
    WHERE l.LogText LIKE 'Login failed%';

    INSERT #Findings
    SELECT TOP (25)
           CASE WHEN COUNT(*) >= 500 OR COUNT(DISTINCT f.UserName) >= 5 THEN 1
                WHEN COUNT(*) >= 50  OR COUNT(DISTINCT f.UserName) >= 3 THEN 2
                ELSE 3 END,
           'Security', 'Failed logins by IP', NULL,
           CONCAT(f.ClientIP, ' - ', COUNT(*), ' failures, ', COUNT(DISTINCT f.UserName), ' distinct user(s), ',
                  CONVERT(varchar(19), MIN(f.LogDate), 120), ' to ', CONVERT(varchar(19), MAX(f.LogDate), 120),
                  ' | users: ',
                  LEFT(STUFF((SELECT DISTINCT ', ' + x.UserName
                              FROM #LoginFail x WHERE x.ClientIP = f.ClientIP
                              FOR XML PATH(''), TYPE).value('.', 'nvarchar(max)'), 1, 2, ''), 1000)),
           CASE WHEN COUNT(DISTINCT f.UserName) >= 3
                THEN 'Many user names from one IP looks like password spraying - identify the host and block it at the firewall.'
                ELSE 'Find the app/job on that host using a wrong or expired password, or block the IP if it is unknown.' END
    FROM #LoginFail f
    GROUP BY f.ClientIP
    ORDER BY COUNT(*) DESC;

    /* Restarts inside the window (each older log file starts with a startup banner) */
    INSERT #Findings
    SELECT 3, 'Error log', 'SQL Server restarted', NULL,
           CONCAT('Startup at ', CONVERT(varchar(19), MIN(LogDate), 120)),
           'Confirm the restart was planned (patching/maintenance).'
    FROM #ErrLog
    WHERE LogText LIKE 'Microsoft SQL Server 20%'
    GROUP BY FileNo;
END TRY
BEGIN CATCH
    INSERT #Findings VALUES (4, 'Health check', 'Could not read SQL Server error log', NULL, ERROR_MESSAGE(), 'Requires securityadmin/sysadmin.');
END CATCH;

/* SQL Agent error log: ErrorLevel 1 = error, 2 = warning */
IF OBJECT_ID('tempdb..#AgentLog') IS NOT NULL DROP TABLE #AgentLog;
CREATE TABLE #AgentLog (LogDate datetime, ErrorLevel int, LogText nvarchar(max));
BEGIN TRY
    INSERT #AgentLog EXEC sys.xp_readerrorlog 0, 2;
    INSERT #Findings
    SELECT TOP (20)
           CASE WHEN ErrorLevel = 1 THEN 2 ELSE 3 END,
           'Agent log', CASE WHEN ErrorLevel = 1 THEN 'SQL Agent error' ELSE 'SQL Agent warning' END, NULL,
           CONCAT(COUNT(*), 'x, last ', CONVERT(varchar(19), MAX(LogDate), 120), ' | ', LEFT(LogText, 500)),
           'Common causes: Database Mail not configured, missing operator, Agent account lacks rights.'
    FROM #AgentLog
    WHERE ErrorLevel IN (1, 2) AND LogDate >= @Since
    GROUP BY ErrorLevel, LogText
    ORDER BY ErrorLevel, COUNT(*) DESC;
END TRY
BEGIN CATCH
    INSERT #Findings VALUES (4, 'Health check', 'Could not read SQL Agent log', NULL, ERROR_MESSAGE(), NULL);
END CATCH;

/* Agent job step failure messages */
INSERT #Findings
SELECT TOP (25) 2, 'Agent log', 'Job step failure message', NULL,
       CONCAT(j.name, ' / step ', h.step_id, ' "', h.step_name, '" at ',
              CONVERT(varchar(19), msdb.dbo.agent_datetime(h.run_date, h.run_time), 120), ' | ', LEFT(h.message, 800)),
       'Fix the underlying step error.'
FROM msdb.dbo.sysjobhistory h
JOIN msdb.dbo.sysjobs j ON j.job_id = h.job_id
WHERE h.step_id > 0 AND h.run_status = 0
  AND msdb.dbo.agent_datetime(h.run_date, h.run_time) >= @Since
ORDER BY h.instance_id DESC;

/* Failed Agent jobs grouped by owner */
IF OBJECT_ID('tempdb..#JobFail') IS NOT NULL DROP TABLE #JobFail;
SELECT ISNULL(SUSER_SNAME(j.owner_sid), CONCAT('<unknown SID ', CONVERT(varchar(100), j.owner_sid, 1), '>')) AS OwnerName,
       j.owner_sid,
       j.name AS JobName,
       msdb.dbo.agent_datetime(h.run_date, h.run_time) AS RunAt
INTO #JobFail
FROM msdb.dbo.sysjobhistory h
JOIN msdb.dbo.sysjobs j ON j.job_id = h.job_id
WHERE h.step_id = 0 AND h.run_status = 0
  AND msdb.dbo.agent_datetime(h.run_date, h.run_time) >= @Since;

INSERT #Findings
SELECT CASE WHEN COUNT(DISTINCT f.JobName) >= 3 OR COUNT(*) >= 20 THEN 2 ELSE 3 END,
       'Agent', 'Failed jobs by owner', NULL,
       CONCAT(f.OwnerName,
              CASE WHEN sp.sid IS NULL THEN ' (login NOT FOUND)'
                   WHEN sp.is_disabled = 1 THEN ' (login DISABLED)'
                   ELSE CONCAT(' (', sp.type_desc, ')') END,
              ' - ', COUNT(*), ' failure(s) across ', COUNT(DISTINCT f.JobName), ' job(s), last ',
              CONVERT(varchar(19), MAX(f.RunAt), 120), ' | jobs: ',
              LEFT(STUFF((SELECT DISTINCT ', ' + x.JobName
                          FROM #JobFail x WHERE x.owner_sid = f.owner_sid
                          FOR XML PATH(''), TYPE).value('.', 'nvarchar(max)'), 1, 2, ''), 1000)),
       'Review these jobs with the owner; see the step failure messages for the cause.'
FROM #JobFail f
LEFT JOIN sys.server_principals sp ON sp.sid = f.owner_sid
GROUP BY f.OwnerName, f.owner_sid, sp.sid, sp.is_disabled, sp.type_desc;

/* Every job owned by a disabled or missing login, whether or not it has failed yet
   (a job that runs weekly/monthly may not have hit the problem inside @LogDays). */
INSERT #Findings
SELECT CASE WHEN j.enabled = 1 THEN 2 ELSE 4 END,
       'Agent', CASE WHEN sp.sid IS NULL THEN 'Job owned by missing login' ELSE 'Job owned by disabled login' END, NULL,
       CONCAT(j.name, ' | owner: ',
              ISNULL(SUSER_SNAME(j.owner_sid), CONCAT('<unknown SID ', CONVERT(varchar(100), j.owner_sid, 1), '>')),
              CASE WHEN sp.sid IS NULL THEN ' (login not found)' ELSE ' (login disabled)' END,
              ' | job ', CASE WHEN j.enabled = 1 THEN 'ENABLED' ELSE 'disabled' END,
              ' | last run: ', ISNULL((SELECT CONVERT(varchar(19), MAX(msdb.dbo.agent_datetime(h.run_date, h.run_time)), 120)
                                       FROM msdb.dbo.sysjobhistory h WHERE h.job_id = j.job_id AND h.step_id = 0), 'never')),
       CONCAT('EXEC msdb.dbo.sp_update_job @job_name = N''', REPLACE(j.name, '''', ''''''), ''', @owner_login_name = N''sa'';')
FROM msdb.dbo.sysjobs j
LEFT JOIN sys.server_principals sp ON sp.sid = j.owner_sid
WHERE sp.sid IS NULL OR sp.is_disabled = 1;

/*=============================================================== Results */
/*  Excel-ready output - always ONE table with the same columns, on every server:
      - # = sort order (Critical first); re-sort by # to restore it after filtering in Excel
      - line breaks and tabs are stripped from every text column, so
        SSMS "Copy with Headers" pastes into Excel one finding per row
      - SSMS: right-click the grid > Save Results As... > CSV opens in Excel
    Tip: Tools > Options > Query Results > SQL Server > Results to Grid >
         tick "Include column headers when copying or saving the results".   */
ShowResults:
SELECT ROW_NUMBER() OVER (ORDER BY Priority, Category, CheckName, DatabaseName) AS [#],
       CONVERT(varchar(19), GETDATE(), 120)                              AS RunDate,
       CAST(@@SERVERNAME AS nvarchar(128))                               AS ServerName,
       CONCAT(@VersionName, ' ', CAST(SERVERPROPERTY('ProductLevel') AS nvarchar(20)),
              ' (build ', @ProductVersion, ')')                          AS ServerVersion,
       Priority,
       CASE Priority WHEN 1 THEN 'Critical' WHEN 2 THEN 'High' WHEN 3 THEN 'Medium' ELSE 'Low/Info' END AS Severity,
       Category,
       CheckName,
       ISNULL(DatabaseName, '')                                          AS DatabaseName,
       LTRIM(RTRIM(REPLACE(REPLACE(REPLACE(ISNULL(Details, ''),        CHAR(13), ' '), CHAR(10), ' '), CHAR(9), ' '))) AS Details,
       LTRIM(RTRIM(REPLACE(REPLACE(REPLACE(ISNULL(Recommendation, ''), CHAR(13), ' '), CHAR(10), ' '), CHAR(9), ' '))) AS Recommendation
FROM #Findings
ORDER BY [#];
