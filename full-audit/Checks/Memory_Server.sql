-- Target and total server memory, plus sys.dm_os_process_memory.
-- Memory_Snapshot1 gives the machine's memory; this shows what SQL Server itself wants and holds.
-- SUMMARY-ROWS: 1
SELECT
    ROUND(MAX(CASE WHEN pc.counter_name = 'Target Server Memory (KB)' THEN pc.cntr_value END) / 1048576.0, 2) AS TargetServerMemoryGB,
    ROUND(MAX(CASE WHEN pc.counter_name = 'Total Server Memory (KB)' THEN pc.cntr_value END) / 1048576.0, 2) AS TotalServerMemoryGB,
    ROUND(MAX(CASE WHEN pc.counter_name = 'Stolen Server Memory (KB)' THEN pc.cntr_value END) / 1048576.0, 2) AS StolenServerMemoryGB,
    ROUND(MAX(CASE WHEN pc.counter_name = 'Granted Workspace Memory (KB)' THEN pc.cntr_value END) / 1048576.0, 2) AS GrantedWorkspaceMemoryGB,
    MAX(CASE WHEN pc.counter_name = 'Memory Grants Outstanding' THEN pc.cntr_value END) AS MemoryGrantsOutstanding,
    MAX(CASE WHEN pc.counter_name = 'Memory Grants Pending' THEN pc.cntr_value END) AS MemoryGrantsPending,
    ROUND(MAX(pm.physical_memory_in_use_kb) / 1048576.0, 2) AS ProcessPhysicalMemoryGB,
    ROUND(MAX(pm.locked_page_allocations_kb) / 1048576.0, 2) AS LockedPagesGB,
    ROUND(MAX(pm.large_page_allocations_kb) / 1048576.0, 2) AS LargePagesGB,
    MAX(pm.memory_utilization_percentage) AS MemoryUtilizationPercent,
    MAX(CAST(pm.process_physical_memory_low AS int)) AS ProcessPhysicalMemoryLow,
    MAX(CAST(pm.process_virtual_memory_low AS int)) AS ProcessVirtualMemoryLow
FROM sys.dm_os_performance_counters AS pc
CROSS JOIN sys.dm_os_process_memory AS pm
WHERE RTRIM(pc.object_name) LIKE '%:Memory Manager'
  AND pc.counter_name IN ('Target Server Memory (KB)', 'Total Server Memory (KB)', 'Stolen Server Memory (KB)',
                          'Granted Workspace Memory (KB)', 'Memory Grants Outstanding', 'Memory Grants Pending');
