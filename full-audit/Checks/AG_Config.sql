-- AG check 1: availability group settings and overall health. Read-only; returns 0 rows on a server with no AG.
SELECT ag.*,
       ags.primary_replica,
       ags.primary_recovery_health_desc,
       ags.secondary_recovery_health_desc,
       ags.synchronization_health_desc
INTO #Result
FROM sys.availability_groups AS ag
LEFT JOIN sys.dm_hadr_availability_group_states AS ags ON ags.group_id = ag.group_id;

SELECT * FROM #Result;
