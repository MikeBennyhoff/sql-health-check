-- Which parts of SQL Server hold the memory (top 15 memory clerks). Answers "what is using the RAM".
-- SUMMARY-ROWS: 8
SELECT TOP (15)
    mc.type AS ClerkType,
    CAST(SUM(mc.pages_kb) / 1024.0 AS decimal(18, 1)) AS MemoryMB
FROM sys.dm_os_memory_clerks AS mc
GROUP BY mc.type
ORDER BY SUM(mc.pages_kb) DESC;
