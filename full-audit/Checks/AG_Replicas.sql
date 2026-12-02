-- AG check 2: replicas, their modes, connection state and last connect error.
-- On a secondary the state columns are only filled for the local replica.
SELECT ag.name AS AGName,
       ar.replica_server_name AS ReplicaServerName,
       ar.endpoint_url,
       ar.availability_mode_desc,
       ar.failover_mode_desc,
       ar.seeding_mode_desc,
       ar.session_timeout,
       ar.primary_role_allow_connections_desc,
       ar.secondary_role_allow_connections_desc,
       ar.backup_priority,
       ar.read_only_routing_url,
       ars.is_local,
       ars.role_desc,
       ars.operational_state_desc,
       ars.connected_state_desc,
       ars.recovery_health_desc,
       ars.synchronization_health_desc,
       ars.last_connect_error_number,
       ars.last_connect_error_description,
       ars.last_connect_error_timestamp
INTO #Result
FROM sys.availability_replicas AS ar
JOIN sys.availability_groups AS ag ON ag.group_id = ar.group_id
LEFT JOIN sys.dm_hadr_availability_replica_states AS ars ON ars.replica_id = ar.replica_id AND ars.group_id = ar.group_id;

SELECT * FROM #Result;
