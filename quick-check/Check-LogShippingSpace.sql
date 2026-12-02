/*============================================================================
  Log Shipping DISK SPACE check  (read-only, T-SQL only - no OS access needed)
  Requires: SQL Server 2016 or later, run as sysadmin.
            No GO batches - run the whole script in SSMS.
  Run on   : the PRIMARY (backup folder) and each SECONDARY (copy folder).
  Answers  : how full are the drives, how much is log shipping using, how fast
             is it growing, when does the drive fill up, and will retention
             cleanup delete something that was never restored.
  Output   : one result set of findings, same columns as SqlQuickCheck.sql
             1 = Critical, 2 = High, 3 = Medium, 4 = Low / Info

  What it cannot see: free space on a UNC share, unless the service account can
  read it and sys.dm_os_enumerate_filesystem exists (2017+, undocumented).
  Every blind spot is reported as its own "could not check" row.
============================================================================*/

/*============================================================== SETTINGS */
DECLARE @FreePctCrit        int = 10;    -- volume free % below this = Critical
DECLARE @FreePctWarn        int = 20;    -- ... below this = High
DECLARE @FreeMBCrit         int = 10240; -- any drive with less than this many MB free = Critical (10 GB)
DECLARE @GrowthDays         int = 7;     -- measure the log backup rate over this many days
DECLARE @DaysUntilFullCrit  int = 7;     -- drive full within this many days = Critical
DECLARE @DaysUntilFullWarn  int = 30;    -- ... within this many days = High
DECLARE @RetentionWarnHours int = 48;    -- flag a backup / copy retention longer than this
DECLARE @LogPctWarn         int = 80;    -- transaction log file more than this % used = High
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

/*------------------------------------------------ 1. Volumes holding database files */
IF OBJECT_ID('tempdb..#Vol') IS NOT NULL DROP TABLE #Vol;
SELECT DISTINCT vs.volume_mount_point, vs.logical_volume_name,
       vs.total_bytes / 1048576 AS total_mb, vs.available_bytes / 1048576 AS free_mb,
       CAST(100.0 * vs.available_bytes / NULLIF(vs.total_bytes, 0) AS decimal(5,1)) AS free_pct
INTO #Vol
FROM sys.master_files mf
CROSS APPLY sys.dm_os_volume_stats(mf.database_id, mf.file_id) vs;

/*------------------------------------------------ 2. Every local fixed drive */
IF OBJECT_ID('tempdb..#Drives') IS NOT NULL DROP TABLE #Drives;
CREATE TABLE #Drives (drive char(1) NOT NULL, free_mb bigint NULL);
BEGIN TRY
    INSERT #Drives (drive, free_mb) EXEC master.dbo.xp_fixeddrives;
END TRY
BEGIN CATCH
    INSERT #Findings VALUES (4, 'Disk', 'Could not check: xp_fixeddrives', NULL,
        LEFT(ERROR_MESSAGE(), 400), 'Only the volumes holding database files are checked. Run as sysadmin to see every drive.');
END CATCH;

/* one row per drive letter / mount point, best numbers available */
IF OBJECT_ID('tempdb..#Disk') IS NOT NULL DROP TABLE #Disk;
SELECT COALESCE(v.volume_mount_point, d.drive + ':\') AS mount,
       v.total_mb, COALESCE(v.free_mb, d.free_mb) AS free_mb, v.free_pct,
       CASE WHEN v.volume_mount_point IS NOT NULL THEN 1 ELSE 0 END AS has_db_files
INTO #Disk
FROM #Vol v
FULL OUTER JOIN #Drives d ON d.drive = LEFT(v.volume_mount_point, 1) AND LEN(v.volume_mount_point) <= 3;

INSERT #Findings
SELECT CASE WHEN free_pct < @FreePctCrit OR free_mb < @FreeMBCrit THEN 1
            WHEN free_pct < @FreePctWarn THEN 2 ELSE 4 END,
       'Disk',
       CASE WHEN free_pct < @FreePctCrit OR free_mb < @FreeMBCrit THEN 'Drive almost full'
            WHEN free_pct < @FreePctWarn THEN 'Drive getting full'
            ELSE 'Drive free space (info)' END,
       NULL,
       CONCAT(mount, ' | free ', free_mb, ' MB',
              CASE WHEN total_mb IS NOT NULL THEN CONCAT(' of ', total_mb, ' MB (', free_pct, ' %)') ELSE ' (total unknown - no database files here)' END,
              CASE WHEN has_db_files = 1 THEN ' | holds database files' ELSE '' END),
       CASE WHEN free_pct < @FreePctWarn OR free_mb < @FreeMBCrit
            THEN 'See the log shipping rows below for what is using it; shorten retention or move the folder.' ELSE '' END
FROM #Disk;

/*------------------------------------------------ 3. Log shipping configuration on this server */
IF OBJECT_ID('tempdb..#LS') IS NOT NULL DROP TABLE #LS;
CREATE TABLE #LS
(
    role             varchar(10)    NOT NULL,   -- PRIMARY / SECONDARY
    database_name    sysname        NOT NULL,   -- local database
    source_database  sysname        NOT NULL,   -- name on the primary (what msdb.backupset records)
    primary_server   sysname        NULL,
    folder           nvarchar(500)  NULL,       -- backup_directory (primary) / backup_destination_directory (secondary)
    share            nvarchar(500)  NULL,       -- backup_share (primary only)
    retention_min    int            NULL,       -- backup_retention_period / file_retention_period
    last_activity_utc datetime      NULL,       -- last backup (primary) / last restore (secondary)
    minutes_behind   int            NULL,       -- secondary only: last_restored_latency
    change_sql       nvarchar(max)  NULL        -- the statement that shortens retention
);

INSERT #LS
SELECT 'PRIMARY', pd.primary_database, pd.primary_database, CAST(SERVERPROPERTY('ServerName') AS sysname),
       pd.backup_directory, pd.backup_share, pd.backup_retention_period, mp.last_backup_date_utc, NULL,
       CONCAT('EXEC master.dbo.sp_change_log_shipping_primary_database @database = N''', pd.primary_database,
              ''', @backup_retention_period = ', @RetentionWarnHours * 60, ';')
FROM msdb.dbo.log_shipping_primary_databases pd
LEFT JOIN msdb.dbo.log_shipping_monitor_primary mp ON mp.primary_id = pd.primary_id
UNION ALL
SELECT 'SECONDARY', sd.secondary_database, s.primary_database, s.primary_server,
       s.backup_destination_directory, NULL, s.file_retention_period, ms.last_restored_date_utc, ms.last_restored_latency,
       CONCAT('EXEC master.dbo.sp_change_log_shipping_secondary_primary @primary_server = N''', s.primary_server,
              ''', @primary_database = N''', s.primary_database, ''', @file_retention_period = ', @RetentionWarnHours * 60, ';')
FROM msdb.dbo.log_shipping_secondary s
JOIN msdb.dbo.log_shipping_secondary_databases sd ON sd.secondary_id = s.secondary_id
LEFT JOIN msdb.dbo.log_shipping_monitor_secondary ms ON ms.secondary_id = s.secondary_id AND ms.secondary_database = sd.secondary_database;

IF NOT EXISTS (SELECT 1 FROM #LS)
BEGIN
    INSERT #Findings VALUES (4, 'Log Shipping', 'No log shipping configured on this server', NULL,
        'Only the drive rows above apply.', 'Run this on the log shipping primary or a secondary.');
    GOTO ShowResults;
END;

/*------------------------------------------------ 4. Growth rate and expected footprint (from msdb) */
/* Log backup bytes per day over the last @GrowthDays days, per source database. On a
   secondary, RESTORE records the restored backup sets in msdb.backupset too, so the
   same query works on both sides.                                                     */
IF OBJECT_ID('tempdb..#Rate') IS NOT NULL DROP TABLE #Rate;
SELECT l.database_name,
       ISNULL(SUM(bs.backup_size), 0) / 1048576.0 / @GrowthDays                      AS mb_per_day,
       ISNULL(SUM(CASE WHEN bs.backup_finish_date >= DATEADD(MINUTE, -l.retention_min, GETDATE())
                       THEN bs.backup_size END), 0) / 1048576.0                     AS mb_in_retention_window,
       COUNT(bs.backup_set_id)                                                       AS backups_counted
INTO #Rate
FROM #LS l
LEFT JOIN msdb.dbo.backupset bs
       ON bs.database_name = l.source_database AND bs.type = 'L'
      AND bs.backup_finish_date >= DATEADD(DAY, -@GrowthDays, GETDATE())
GROUP BY l.database_name;

/*------------------------------------------------ 5. What is actually in the folder (2017+, undocumented DMF) */
IF OBJECT_ID('tempdb..#Folder') IS NOT NULL DROP TABLE #Folder;
CREATE TABLE #Folder (folder nvarchar(500) NOT NULL, files int NULL, total_mb bigint NULL, oldest_hours int NULL, newest_hours int NULL, error nvarchar(400) NULL);

IF OBJECT_ID('sys.dm_os_enumerate_filesystem') IS NOT NULL
BEGIN
    DECLARE @folder nvarchar(500), @sql nvarchar(max);
    DECLARE folders CURSOR LOCAL FAST_FORWARD FOR
        SELECT DISTINCT folder FROM #LS WHERE folder IS NOT NULL;
    OPEN folders;
    FETCH NEXT FROM folders INTO @folder;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        BEGIN TRY
            SET @sql = N'INSERT #Folder (folder, files, total_mb, oldest_hours, newest_hours)
                         SELECT @f, COUNT(*), ISNULL(SUM(size_in_bytes), 0) / 1048576,
                                DATEDIFF(HOUR, MIN(last_write_time), GETDATE()), DATEDIFF(HOUR, MAX(last_write_time), GETDATE())
                         FROM sys.dm_os_enumerate_filesystem(@f, N''*'')
                         WHERE is_directory = 0;';
            EXEC sp_executesql @sql, N'@f nvarchar(500)', @f = @folder;
        END TRY
        BEGIN CATCH
            INSERT #Folder (folder, error) VALUES (@folder, LEFT(ERROR_MESSAGE(), 400));
        END CATCH;
        FETCH NEXT FROM folders INTO @folder;
    END;
    CLOSE folders; DEALLOCATE folders;
END
ELSE
    INSERT #Folder (folder, error)
    SELECT DISTINCT folder, 'sys.dm_os_enumerate_filesystem not available on this build - folder contents not listed; sizes below are estimated from msdb'
    FROM #LS WHERE folder IS NOT NULL;

INSERT #Findings
SELECT 4, 'Log Shipping', 'Could not check: folder contents', NULL, CONCAT(f.folder, ' | ', f.error),
       'Usually the SQL Server service account cannot read that path. The msdb estimate still applies.'
FROM #Folder f WHERE f.error IS NOT NULL;

/*------------------------------------------------ 6. Per-database space picture */
INSERT #Findings
SELECT CASE WHEN x.days_until_full IS NOT NULL AND x.days_until_full <= @DaysUntilFullCrit THEN 1
            WHEN x.steady_state_mb > x.drive_free_mb                                     THEN 1
            WHEN x.days_until_full IS NOT NULL AND x.days_until_full <= @DaysUntilFullWarn THEN 2
            ELSE 4 END,
       'Log Shipping',
       CASE WHEN x.steady_state_mb > x.drive_free_mb THEN 'Retention window does not fit on the drive'
            WHEN x.days_until_full IS NOT NULL AND x.days_until_full <= @DaysUntilFullWarn THEN 'Drive will fill if cleanup stops'
            ELSE 'Log shipping space (info)' END,
       l.database_name,
       CONCAT(l.role, ' | folder ', ISNULL(l.folder, '-'),
              ' | drive free ', ISNULL(CAST(x.drive_free_mb AS varchar(20)), 'unknown (UNC or not local)'), ' MB',
              ' | log backups ', CAST(CAST(r.mb_per_day AS decimal(12,1)) AS varchar(20)), ' MB/day over ', @GrowthDays, ' days',
              ' | retention ', l.retention_min / 60, ' h -> steady state ~', CAST(x.steady_state_mb AS bigint), ' MB',
              ' | in folder now: ', CASE WHEN f.total_mb IS NOT NULL THEN CONCAT(f.total_mb, ' MB in ', f.files, ' files, oldest ', f.oldest_hours, ' h')
                                         ELSE CONCAT('~', CAST(r.mb_in_retention_window AS bigint), ' MB (msdb estimate)') END,
              ' | if cleanup stopped: full in ', ISNULL(CAST(x.days_until_full AS varchar(20)), 'n/a'), ' days'),
       CASE WHEN x.steady_state_mb > x.drive_free_mb
            THEN CONCAT('Shorten retention or move the folder. To set ', @RetentionWarnHours, ' h: ', l.change_sql)
            WHEN x.days_until_full IS NOT NULL AND x.days_until_full <= @DaysUntilFullWarn
            THEN 'Check this weekly. If the "oldest" file age passes the retention, cleanup has stopped - see the row below.'
            ELSE '' END
FROM #LS l
JOIN #Rate r ON r.database_name = l.database_name
LEFT JOIN #Folder f ON f.folder = l.folder AND f.error IS NULL
OUTER APPLY (SELECT TOP (1) d.free_mb FROM #Disk d
             WHERE l.folder LIKE '[A-Za-z]:%' AND LEFT(d.mount, 1) = LEFT(l.folder, 1)
             ORDER BY LEN(d.mount) DESC) dr
CROSS APPLY (SELECT dr.free_mb AS drive_free_mb,
                    r.mb_per_day * l.retention_min / 1440.0 AS steady_state_mb,
                    CASE WHEN r.mb_per_day > 0 AND dr.free_mb IS NOT NULL THEN CAST(dr.free_mb / r.mb_per_day AS bigint) END AS days_until_full) x;

/* Cleanup not running: files older than retention are still in the folder */
INSERT #Findings
SELECT 2, 'Log Shipping', 'Retention cleanup is not deleting files', l.database_name,
       CONCAT(l.role, ' | folder ', l.folder, ' | oldest file ', f.oldest_hours, ' h old, retention is ', l.retention_min / 60, ' h | ', f.total_mb, ' MB in ', f.files, ' files'),
       CASE WHEN l.role = 'PRIMARY' THEN 'Cleanup runs inside the LSBackup job; if it is disabled or failing nothing is deleted. Check Check-LogShipping.sql job rows.'
            ELSE 'Cleanup runs inside the LSCopy / LSRestore jobs; if they are disabled or failing nothing is deleted.' END
FROM #LS l
JOIN #Folder f ON f.folder = l.folder AND f.error IS NULL
WHERE f.oldest_hours > l.retention_min / 60 + 6;   -- 6 h grace for the next cleanup pass

/*------------------------------------------------ 7. Retention vs restore lag (the silent chain break) */
/* On a secondary, files older than file_retention_period are deleted whether or not they
   were restored. If restores are behind by most of the retention, the next cleanup
   removes a file the chain still needs.                                                  */
INSERT #Findings
SELECT CASE WHEN lag_min >= l.retention_min * 0.8 THEN 1 ELSE 2 END,
       'Log Shipping', 'Restore lag is approaching the file retention period', l.database_name,
       CONCAT('behind by ', lag_min, ' min | file retention ', l.retention_min, ' min (', l.retention_min / 60, ' h)',
              ' | last restore ', ISNULL(CONVERT(varchar(19), l.last_activity_utc, 120), 'NEVER'), ' UTC'),
       'Get the restore job caught up now, or lengthen file_retention_period temporarily. If a needed file is deleted the secondary must be re-initialized.'
FROM #LS l
CROSS APPLY (SELECT ISNULL(NULLIF(l.minutes_behind, 0), DATEDIFF(MINUTE, l.last_activity_utc, GETUTCDATE())) AS lag_min) g
WHERE l.role = 'SECONDARY' AND l.retention_min > 0
  AND lag_min >= l.retention_min * 0.5;

/* Long retention */
INSERT #Findings
SELECT 3, 'Log Shipping', 'Retention longer than ' + CAST(@RetentionWarnHours AS varchar(10)) + ' h', l.database_name,
       CONCAT(l.role, ' | ', CASE l.role WHEN 'PRIMARY' THEN 'backup_retention_period' ELSE 'file_retention_period' END,
              ' = ', l.retention_min / 60, ' h | folder ', ISNULL(l.folder, '-')),
       CONCAT('Every extra hour of retention is another hour of log backups on disk. To set ', @RetentionWarnHours, ' h: ', l.change_sql)
FROM #LS l
WHERE l.retention_min > @RetentionWarnHours * 60;

/*------------------------------------------------ 8. Transaction log files */
IF OBJECT_ID('tempdb..#LogSpace') IS NOT NULL DROP TABLE #LogSpace;
CREATE TABLE #LogSpace (database_name sysname, log_size_mb real, log_used_pct real, status int);
BEGIN TRY
    INSERT #LogSpace EXEC ('DBCC SQLPERF(LOGSPACE) WITH NO_INFOMSGS');
END TRY
BEGIN CATCH
    INSERT #Findings VALUES (4, 'Disk', 'Could not check: DBCC SQLPERF(LOGSPACE)', NULL, LEFT(ERROR_MESSAGE(), 400), '');
END CATCH;

INSERT #Findings
SELECT CASE WHEN ls.log_used_pct >= 95 THEN 1 ELSE 2 END,
       'Disk', 'Transaction log file nearly full', d.name,
       CONCAT('log ', CAST(ls.log_size_mb AS bigint), ' MB, ', CAST(ls.log_used_pct AS decimal(5,1)), ' % used',
              ' | waiting on: ', d.log_reuse_wait_desc,
              ' | autogrow: ', CASE WHEN mf.growth = 0 THEN 'OFF'
                                    WHEN mf.is_percent_growth = 1 THEN CAST(mf.growth AS varchar(10)) + ' %'
                                    ELSE CAST(CAST(mf.growth AS bigint) * 8 / 1024 AS varchar(20)) + ' MB' END,
              ' | max size: ', CASE WHEN mf.max_size = -1 THEN 'unlimited' ELSE CAST(CAST(mf.max_size AS bigint) * 8 / 1024 AS varchar(20)) + ' MB' END,
              CASE WHEN l.role IS NOT NULL THEN ' | log shipping ' + l.role ELSE '' END),
       CASE d.log_reuse_wait_desc
            WHEN 'LOG_BACKUP' THEN 'Log backups are not running or not keeping up - with log shipping this is the LSBackup job. Fix it before the drive fills.'
            WHEN 'ACTIVE_TRANSACTION' THEN 'A long-running transaction is holding the log. Find it with DBCC OPENTRAN.'
            WHEN 'REPLICATION' THEN 'Replication / CDC has not read the log yet.'
            ELSE 'See log_reuse_wait_desc; the log cannot be reused until that clears.' END
FROM #LogSpace ls
JOIN sys.databases d ON d.name = ls.database_name
JOIN sys.master_files mf ON mf.database_id = d.database_id AND mf.type_desc = 'LOG' AND mf.file_id = 2
LEFT JOIN #LS l ON l.database_name = d.name
WHERE ls.log_used_pct >= @LogPctWarn
  AND d.name NOT IN ('tempdb');

/* Log file can still grow into an almost-full drive */
INSERT #Findings
SELECT 2, 'Disk', 'Transaction log can grow into a nearly full drive', d.name,
       CONCAT('log file ', mf.physical_name, ' | ', CAST(mf.size AS bigint) * 8 / 1024, ' MB now | autogrow ',
              CASE WHEN mf.is_percent_growth = 1 THEN CAST(mf.growth AS varchar(10)) + ' %' ELSE CAST(CAST(mf.growth AS bigint) * 8 / 1024 AS varchar(20)) + ' MB' END,
              ' | max size ', CASE WHEN mf.max_size = -1 THEN 'unlimited' ELSE CAST(CAST(mf.max_size AS bigint) * 8 / 1024 AS varchar(20)) + ' MB' END,
              ' | drive free ', dk.free_mb, ' MB (', dk.free_pct, ' %)'),
       'If log shipping stalls this file will take the rest of the drive. Fix the stall first; a max size only trades "disk full" for "database down".'
FROM sys.master_files mf
JOIN sys.databases d ON d.database_id = mf.database_id
JOIN #Disk dk ON dk.has_db_files = 1 AND mf.physical_name LIKE dk.mount + '%'
WHERE mf.type_desc = 'LOG' AND mf.growth > 0 AND mf.max_size = -1
  AND dk.free_pct < @FreePctWarn
  AND EXISTS (SELECT 1 FROM #LS l WHERE l.database_name = d.name);

IF NOT EXISTS (SELECT 1 FROM #Findings WHERE Priority < 4)
    INSERT #Findings VALUES (4, 'Log Shipping', 'No space problems found', NULL,
        'Drives above threshold, retention windows fit, cleanup running, restores inside retention, logs not full.', '');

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
