/*============================================================================
  Log Shipping check  (read-only)
  Requires: SQL Server 2016 or later, run as sysadmin.
            No GO batches - run the whole script in SSMS.
  Run on   : the PRIMARY (backup side), each SECONDARY (copy/restore side),
             or the monitor server if one was configured (it sees both).
             msdb's log shipping tables only hold the roles this server plays.
  Output   : one result set of findings, same columns as SqlQuickCheck.sql
             1 = Critical, 2 = High, 3 = Medium, 4 = Low / Info
============================================================================*/

/*============================================================== SETTINGS */
DECLARE @LagMinutes    int = 240;   -- alert when the secondary is more than this far behind (4 h)
DECLARE @WarnMinutes   int = 60;    -- warn above this
DECLARE @ErrorDays     int = 7;     -- look back this many days for log shipping agent errors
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

IF NOT EXISTS (SELECT 1 FROM msdb.dbo.log_shipping_monitor_primary)
   AND NOT EXISTS (SELECT 1 FROM msdb.dbo.log_shipping_monitor_secondary)
BEGIN
    INSERT #Findings VALUES (4, 'Log Shipping', 'No log shipping configured on this server', NULL,
        'msdb log_shipping_monitor_primary and _secondary are both empty.',
        'Run this on the primary, a secondary, or the monitor server.');
    GOTO ShowResults;
END;

/* Agent job state, looked up by job_id */
IF OBJECT_ID('tempdb..#Jobs') IS NOT NULL DROP TABLE #Jobs;
SELECT j.job_id, j.name, j.enabled,
       js.last_run_outcome,                          -- 0 fail, 1 success, 3 cancelled, 5 unknown
       CASE WHEN js.last_run_date > 0
            THEN msdb.dbo.agent_datetime(js.last_run_date, js.last_run_time) END AS last_run,
       js.last_outcome_message
INTO #Jobs
FROM msdb.dbo.sysjobs j
LEFT JOIN msdb.dbo.sysjobservers js ON js.job_id = j.job_id AND js.server_id = 0;

/*======================================================= PRIMARY side */
/* Backup age. Times are UTC in the monitor tables, so compare with GETUTCDATE(). */
INSERT #Findings
SELECT CASE WHEN mp.last_backup_date_utc IS NULL OR DATEDIFF(MINUTE, mp.last_backup_date_utc, GETUTCDATE()) >= @LagMinutes THEN 1
            WHEN DATEDIFF(MINUTE, mp.last_backup_date_utc, GETUTCDATE()) >= @WarnMinutes
              OR DATEDIFF(MINUTE, mp.last_backup_date_utc, GETUTCDATE()) >= mp.backup_threshold THEN 2
            ELSE 4 END,
       'Log Shipping',
       CASE WHEN mp.last_backup_date_utc IS NULL THEN 'Primary: no log backup ever taken by log shipping'
            WHEN DATEDIFF(MINUTE, mp.last_backup_date_utc, GETUTCDATE()) >= @WarnMinutes
              OR DATEDIFF(MINUTE, mp.last_backup_date_utc, GETUTCDATE()) >= mp.backup_threshold THEN 'Primary: log backup is late'
            ELSE 'Primary: log backup status (info)' END,
       mp.primary_database,
       CONCAT('Last backup ', ISNULL(CONVERT(varchar(19), mp.last_backup_date, 120), 'NEVER'),
              ' (', ISNULL(CAST(DATEDIFF(MINUTE, mp.last_backup_date_utc, GETUTCDATE()) AS varchar(12)), '-'), ' min ago)',
              ' | log shipping''s own alert threshold = ', mp.backup_threshold, ' min',
              CASE WHEN mp.threshold_alert_enabled = 0 THEN ' (alert DISABLED)' ELSE '' END,
              ' | last file ', ISNULL(mp.last_backup_file, '-'),
              ' | backup folder ', ISNULL(pd.backup_directory, '-')),
       CASE WHEN mp.last_backup_date_utc IS NULL OR DATEDIFF(MINUTE, mp.last_backup_date_utc, GETUTCDATE()) >= @WarnMinutes
            THEN 'Check the LSBackup job (row below) and that the backup folder is reachable. Every minute here is data you would lose.'
            ELSE '' END
FROM msdb.dbo.log_shipping_monitor_primary mp
LEFT JOIN msdb.dbo.log_shipping_primary_databases pd ON pd.primary_id = mp.primary_id;   -- a monitor server lists remote primaries here too

/* Backup job disabled or failing */
INSERT #Findings
SELECT CASE WHEN j.enabled = 0 OR j.last_run_outcome = 0 THEN 1 ELSE 2 END,
       'Log Shipping',
       CASE WHEN j.enabled = 0 THEN 'Primary: backup job DISABLED'
            WHEN j.last_run_outcome = 0 THEN 'Primary: backup job FAILED on its last run'
            ELSE 'Primary: backup job missing' END,
       pd.primary_database,
       CONCAT('Job ', ISNULL(j.name, CAST(pd.backup_job_id AS varchar(40))),
              ' | last run ', ISNULL(CONVERT(varchar(19), j.last_run, 120), 'never'),
              ' | ', ISNULL(j.last_outcome_message, '')),
       'Enable / fix the LSBackup job. While it is down nothing ships.'
FROM msdb.dbo.log_shipping_primary_databases pd
LEFT JOIN #Jobs j ON j.job_id = pd.backup_job_id
WHERE j.job_id IS NULL OR j.enabled = 0 OR j.last_run_outcome = 0;

/* Primary database not in FULL / BULK_LOGGED recovery, or not online */
INSERT #Findings
SELECT 1, 'Log Shipping', 'Primary database cannot ship logs', pd.primary_database,
       CONCAT('Recovery = ', ISNULL(d.recovery_model_desc, 'DB MISSING'), ' | state = ', ISNULL(d.state_desc, 'MISSING')),
       'Log shipping needs FULL or BULK_LOGGED recovery and an online database. Switching to SIMPLE broke the chain: re-initialize the secondary.'
FROM msdb.dbo.log_shipping_primary_databases pd
LEFT JOIN sys.databases d ON d.name = pd.primary_database
WHERE d.name IS NULL OR d.recovery_model_desc = 'SIMPLE' OR d.state_desc <> 'ONLINE';

/*===================================================== SECONDARY side */
/* Restore lag. last_restored_latency = minutes between the backup being taken on the
   primary and it being restored here - the true "how far behind" number.                 */
INSERT #Findings
SELECT CASE WHEN ms.last_restored_date_utc IS NULL
              OR ISNULL(ms.last_restored_latency, 0) >= @LagMinutes
              OR DATEDIFF(MINUTE, ms.last_restored_date_utc, GETUTCDATE()) >= @LagMinutes THEN 1
            WHEN ISNULL(ms.last_restored_latency, 0) >= @WarnMinutes
              OR DATEDIFF(MINUTE, ms.last_restored_date_utc, GETUTCDATE()) >= @WarnMinutes
              OR DATEDIFF(MINUTE, ms.last_restored_date_utc, GETUTCDATE()) >= ms.restore_threshold THEN 2
            ELSE 4 END,
       'Log Shipping',
       CASE WHEN ms.last_restored_date_utc IS NULL THEN 'Secondary: nothing restored yet'
            WHEN ISNULL(ms.last_restored_latency, 0) >= @WarnMinutes
              OR DATEDIFF(MINUTE, ms.last_restored_date_utc, GETUTCDATE()) >= @WarnMinutes
              OR DATEDIFF(MINUTE, ms.last_restored_date_utc, GETUTCDATE()) >= ms.restore_threshold THEN 'Secondary: restore is behind'
            ELSE 'Secondary: restore status (info)' END,
       ms.secondary_database,
       CONCAT('From ', ms.primary_server, '.', ms.primary_database,
              ' | last copied ', ISNULL(CONVERT(varchar(19), ms.last_copied_date, 120), 'NEVER'),
              ' (', ISNULL(CAST(DATEDIFF(MINUTE, ms.last_copied_date_utc, GETUTCDATE()) AS varchar(12)), '-'), ' min ago)',
              ' | last restored ', ISNULL(CONVERT(varchar(19), ms.last_restored_date, 120), 'NEVER'),
              ' (', ISNULL(CAST(DATEDIFF(MINUTE, ms.last_restored_date_utc, GETUTCDATE()) AS varchar(12)), '-'), ' min ago)',
              ' | data is ', ISNULL(CAST(ms.last_restored_latency AS varchar(12)), '-'), ' min behind the primary',
              ' | log shipping''s own alert threshold = ', ms.restore_threshold, ' min',
              CASE WHEN ms.threshold_alert_enabled = 0 THEN ' (alert DISABLED)' ELSE '' END,
              ' | restore delay setting = ', ISNULL(CAST(sd.restore_delay AS varchar(12)), '-'), ' min',
              ' | mode = ', CASE sd.restore_mode WHEN 0 THEN 'NORECOVERY' WHEN 1 THEN 'STANDBY (readable)' ELSE '-' END),
       CASE WHEN ms.last_copied_date_utc IS NULL OR DATEDIFF(MINUTE, ms.last_copied_date_utc, GETUTCDATE()) >= @WarnMinutes
            THEN 'Copy is behind: check the LSCopy job and the share path from this server.'
            WHEN ms.last_restored_date_utc IS NULL OR DATEDIFF(MINUTE, ms.last_restored_date_utc, GETUTCDATE()) >= @WarnMinutes
            THEN 'Copy is fine, restore is behind: check the LSRestore job; a STANDBY secondary with users connected blocks restores unless disconnect_users is set.'
            ELSE '' END
FROM msdb.dbo.log_shipping_monitor_secondary ms
LEFT JOIN msdb.dbo.log_shipping_secondary_databases sd ON sd.secondary_id = ms.secondary_id AND sd.secondary_database = ms.secondary_database;

/* Copy / restore jobs disabled or failing */
INSERT #Findings
SELECT CASE WHEN j.enabled = 0 OR j.last_run_outcome = 0 THEN 1 ELSE 2 END,
       'Log Shipping',
       CONCAT('Secondary: ', x.kind, ' job ',
              CASE WHEN j.job_id IS NULL THEN 'missing' WHEN j.enabled = 0 THEN 'DISABLED' ELSE 'FAILED on its last run' END),
       sd.secondary_database,
       CONCAT('Job ', ISNULL(j.name, CAST(x.job_id AS varchar(40))),
              ' | last run ', ISNULL(CONVERT(varchar(19), j.last_run, 120), 'never'),
              ' | ', ISNULL(j.last_outcome_message, '')),
       CONCAT('Enable / fix the ', x.kind, ' job. Until then the secondary falls further behind.')
FROM msdb.dbo.log_shipping_secondary s
JOIN msdb.dbo.log_shipping_secondary_databases sd ON sd.secondary_id = s.secondary_id
CROSS APPLY (VALUES ('copy', s.copy_job_id), ('restore', s.restore_job_id)) x (kind, job_id)
LEFT JOIN #Jobs j ON j.job_id = x.job_id
WHERE j.job_id IS NULL OR j.enabled = 0 OR j.last_run_outcome = 0;

/* Secondary database is not in a restoring state - someone recovered it, log shipping is dead */
INSERT #Findings
SELECT 1, 'Log Shipping', 'Secondary database is no longer restoring', sd.secondary_database,
       CONCAT('State = ', ISNULL(d.state_desc, 'DB MISSING'),
              CASE WHEN d.is_in_standby = 1 THEN ' (STANDBY)' ELSE '' END),
       'A log shipping secondary must stay RESTORING or STANDBY. If it was recovered (RESTORE WITH RECOVERY) the chain is broken: re-initialize from a fresh full backup.'
FROM msdb.dbo.log_shipping_secondary_databases sd
LEFT JOIN sys.databases d ON d.name = sd.secondary_database
WHERE d.name IS NULL OR (d.state_desc <> 'RESTORING' AND d.is_in_standby = 0);

/*====================================================== Recent errors */
INSERT #Findings
SELECT 2, 'Log Shipping',
       CONCAT('Log shipping ', CASE e.agent_type WHEN 0 THEN 'backup' WHEN 1 THEN 'copy' WHEN 2 THEN 'restore' ELSE '?' END,
              ' agent errors in last ', @ErrorDays, ' days'),
       e.database_name,
       CONCAT(COUNT(*), ' error(s) | last ', CONVERT(varchar(19), MAX(e.log_time), 120),
              ' | ', LEFT((SELECT TOP (1) x.message FROM msdb.dbo.log_shipping_monitor_error_detail x
                           WHERE x.agent_id = e.agent_id AND x.agent_type = e.agent_type
                             AND x.log_time_utc >= DATEADD(DAY, -@ErrorDays, GETUTCDATE())
                           ORDER BY x.log_time_utc DESC, x.sequence_number DESC), 400)),
       'Read the full message in msdb.dbo.log_shipping_monitor_error_detail; the job history has the same text.'
FROM msdb.dbo.log_shipping_monitor_error_detail e
WHERE e.log_time_utc >= DATEADD(DAY, -@ErrorDays, GETUTCDATE())
GROUP BY e.agent_id, e.agent_type, e.database_name;

IF NOT EXISTS (SELECT 1 FROM #Findings WHERE Priority < 4)
    INSERT #Findings VALUES (4, 'Log Shipping', 'No log shipping problems found', NULL,
        'Backups, copies and restores all inside threshold; jobs enabled and succeeding; no agent errors.', '');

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
