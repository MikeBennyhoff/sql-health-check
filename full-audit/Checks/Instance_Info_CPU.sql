-- SUMMARY-ROWS: 1
SELECT
    @C AS ServerLabel,
    @@SERVERNAME AS ServerName,
    GETDATE() AS CaptureDate,
    cpu_count AS [Logical CPU Count],
    hyperthread_ratio AS [Hyperthread Ratio],
    cpu_count / hyperthread_ratio AS [Physical CPU Count],
    scheduler_count AS [Scheduler Count],
    max_workers_count AS [Max Workers Count],
    sqlserver_start_time AS [SQL Server Start Time],
    affinity_type_desc AS [Affinity Type]
FROM sys.dm_os_sys_info;
