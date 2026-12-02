-- SUMMARY-ROWS: 1
-- The counter lookups are limited to the right counter object
-- so a named instance or several NUMA nodes cannot return more than one value.
DECLARE @BufferCacheHitRatioPercentage FLOAT;
SELECT @BufferCacheHitRatioPercentage = a.cntr_value * 100.0 / NULLIF(b.cntr_value, 0)
FROM sys.dm_os_performance_counters a
JOIN sys.dm_os_performance_counters b
  ON b.object_name = a.object_name AND b.counter_name = 'Buffer cache hit ratio base'
WHERE a.counter_name = 'Buffer cache hit ratio';

DECLARE @PageLifeExpectancy INT;
SELECT @PageLifeExpectancy = cntr_value
FROM sys.dm_os_performance_counters
WHERE counter_name = 'Page life expectancy' AND object_name LIKE '%Buffer Manager%';

DECLARE @MemoryGrantsPending INT;
SELECT @MemoryGrantsPending = cntr_value
FROM sys.dm_os_performance_counters
WHERE counter_name = 'Memory Grants Pending' AND object_name LIKE '%Memory Manager%';

SELECT
    @C AS ServerLabel,
    @DT AS CaptureDate,
    @DT_10 AS CaptureDate_10,
    @@SERVERNAME AS ServerName,
    ROUND(total_physical_memory_kb / 1048576.0, 2) AS total_physical_memory_gb,
    ROUND(available_physical_memory_kb / 1048576.0, 2) AS available_physical_memory_gb,
    ROUND((total_physical_memory_kb - available_physical_memory_kb) / 1048576.0, 2) AS memory_used_gb,
    CAST(100.0 * (total_physical_memory_kb - available_physical_memory_kb) / total_physical_memory_kb AS DECIMAL(5,2)) AS memory_used_percent,
    ROUND(total_page_file_kb / 1048576.0, 2) AS total_page_file_gb,
    ROUND(available_page_file_kb / 1048576.0, 2) AS available_page_file_gb,
    ROUND((total_page_file_kb - available_page_file_kb) / 1048576.0, 2) AS page_file_used_gb,
    CAST(100.0 * (total_page_file_kb - available_page_file_kb) / total_page_file_kb AS DECIMAL(5,2)) AS page_file_used_percent,
    system_memory_state_desc,
    @BufferCacheHitRatioPercentage AS BufferCacheHitRatioPercentage,
    @PageLifeExpectancy AS PageLifeExpectancy,
    @MemoryGrantsPending AS MemoryGrantsPending
FROM sys.dm_os_sys_memory;
