-- CPU use per minute for roughly the last four hours, from the scheduler monitor.
-- Read-only.
-- SUMMARY-ROWS: 20
DECLARE @ms bigint = (SELECT ms_ticks FROM sys.dm_os_sys_info);
SELECT q.EventTime, q.SqlCpuPercent, q.SystemIdlePercent, 100 - q.SystemIdlePercent - q.SqlCpuPercent AS OtherProcessPercent
INTO #Result
FROM (SELECT TOP (256) DATEADD(ms, -1 * (@ms - x.[timestamp]), GETDATE()) AS EventTime,
             x.rec.value('(./Record/SchedulerMonitorEvent/SystemHealth/ProcessUtilization)[1]', 'int') AS SqlCpuPercent,
             x.rec.value('(./Record/SchedulerMonitorEvent/SystemHealth/SystemIdle)[1]', 'int') AS SystemIdlePercent
      FROM (SELECT [timestamp], CONVERT(xml, record) AS rec FROM sys.dm_os_ring_buffers
            WHERE ring_buffer_type = N'RING_BUFFER_SCHEDULER_MONITOR' AND record LIKE N'%<SystemHealth>%') AS x
      ORDER BY x.[timestamp] DESC) AS q;

SELECT * FROM #Result;
