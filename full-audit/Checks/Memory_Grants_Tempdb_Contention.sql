-- Queries waiting for a memory grant, the memory grant semaphores, and tasks waiting on tempdb allocation pages.
-- Read-only.
-- SUMMARY-ROWS: 20
CREATE TABLE #Result (Kind varchar(40), Name nvarchar(200), Value bigint NULL, Detail nvarchar(400));

INSERT INTO #Result
SELECT 'Pending memory grant', CONVERT(nvarchar(10), session_id), requested_memory_kb, N'Waiting ' + CONVERT(nvarchar(20), wait_time_ms) + N' ms'
FROM sys.dm_exec_query_memory_grants WHERE grant_time IS NULL;

INSERT INTO #Result
SELECT 'Resource semaphore', CONVERT(nvarchar(10), resource_semaphore_id) + N' / pool ' + CONVERT(nvarchar(10), pool_id), waiter_count,
       N'Granted ' + CONVERT(nvarchar(20), grantee_count) + N'; available KB ' + CONVERT(nvarchar(30), available_memory_kb)
FROM sys.dm_exec_query_resource_semaphores;

INSERT INTO #Result
SELECT 'tempdb allocation contention', CONVERT(nvarchar(10), session_id), wait_duration_ms, resource_description
FROM sys.dm_os_waiting_tasks WHERE wait_type LIKE N'PAGELATCH%' AND resource_description LIKE N'2:%';

SELECT * FROM #Result;
