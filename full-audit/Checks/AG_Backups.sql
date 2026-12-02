-- AG check 6: backup preference vs where backups really ran, per AG database, on THIS replica.
-- Compare the replicas: the preferred replica should hold the recent full/log backups.
SELECT ag.name AS AGName,
       d.name AS DatabaseName,
       ag.automated_backup_preference_desc AS BackupPreference,
       sys.fn_hadr_backup_is_preferred_replica(d.name) AS IsPreferredBackupReplicaHere,
       (SELECT MAX(b.backup_finish_date) FROM msdb.dbo.backupset AS b
         WHERE b.database_name = d.name COLLATE DATABASE_DEFAULT AND b.type = 'D' AND b.is_copy_only = 0) AS LastFullBackup,
       (SELECT MAX(b.backup_finish_date) FROM msdb.dbo.backupset AS b
         WHERE b.database_name = d.name COLLATE DATABASE_DEFAULT AND b.type = 'I') AS LastDiffBackup,
       (SELECT MAX(b.backup_finish_date) FROM msdb.dbo.backupset AS b
         WHERE b.database_name = d.name COLLATE DATABASE_DEFAULT AND b.type = 'L') AS LastLogBackup,
       (SELECT MAX(b.backup_finish_date) FROM msdb.dbo.backupset AS b
         WHERE b.database_name = d.name COLLATE DATABASE_DEFAULT AND b.type = 'D' AND b.is_copy_only = 1) AS LastCopyOnlyFull
INTO #Result
FROM sys.databases AS d
JOIN sys.dm_hadr_database_replica_states AS drs ON drs.database_id = d.database_id AND drs.is_local = 1
JOIN sys.availability_groups AS ag ON ag.group_id = drs.group_id;

SELECT * FROM #Result;
