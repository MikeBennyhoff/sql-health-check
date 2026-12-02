-- AG check 4: per-database synchronization health, queues, rates and lag (real RPO / RTO). SQL Server 2016 or later.
-- On a secondary the DMV only returns the local replica's rows.
-- SUMMARY-ROWS: 20
SELECT ag.name AS AGName,
       ar.replica_server_name AS ReplicaServerName,
       DB_NAME(drs.database_id) AS DatabaseName,
       drs.is_local,
       drs.is_primary_replica,
       drs.synchronization_state_desc,
       drs.synchronization_health_desc,
       drs.database_state_desc,
       drs.is_suspended,
       drs.suspend_reason_desc,
       drs.log_send_queue_size,
       drs.log_send_rate,
       drs.redo_queue_size,
       drs.redo_rate,
       drs.last_commit_time,
       drs.last_hardened_time,
       drs.last_redone_time,
       drs.secondary_lag_seconds
INTO #Result
FROM sys.dm_hadr_database_replica_states AS drs
JOIN sys.availability_replicas AS ar ON ar.replica_id = drs.replica_id
JOIN sys.availability_groups AS ag ON ag.group_id = drs.group_id;

SELECT * FROM #Result;
