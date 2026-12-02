WITH ReadWriteStats AS (
    SELECT
        database_id,
        SUM(user_seeks + user_scans + user_lookups) AS total_reads,
        SUM(user_updates) AS total_writes
    FROM sys.dm_db_index_usage_stats
    GROUP BY database_id
),
TotalStats AS (
    SELECT SUM(total_reads) AS overall_reads, SUM(total_writes) AS overall_writes
    FROM ReadWriteStats
)
SELECT
    @ServerLabel AS ServerLabel,
    @@SERVERNAME AS ServerName,
    GETDATE() AS CaptureDate,
    DB_NAME(database_id) AS [Database],
    CASE WHEN total_reads + total_writes = 0 THEN 0
         ELSE CAST(total_reads AS FLOAT) / NULLIF(total_reads + total_writes, 0) * 100 END AS [ReadPercent],
    CASE WHEN total_reads + total_writes = 0 THEN 0
         ELSE CAST(total_writes AS FLOAT) / NULLIF(total_reads + total_writes, 0) * 100 END AS [WritePercent]
FROM ReadWriteStats
CROSS JOIN TotalStats;
