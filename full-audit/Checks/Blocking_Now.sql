-- Requests that were blocked, were blocking, or had run for more than 60 seconds at the moment of sampling.
-- Read-only.
-- SUMMARY-ROWS: 20
SELECT r.session_id AS SessionId, r.blocking_session_id AS BlockingSessionId, DB_NAME(r.database_id) AS DatabaseName, r.status AS StatusDesc,
       r.command AS Command, r.wait_type AS WaitType, r.wait_time AS WaitTimeMs, r.total_elapsed_time / 1000 AS ElapsedSec,
       s.login_name AS LoginName, s.host_name AS HostName, s.program_name AS ProgramName, LEFT(t.text, 300) AS SqlText
INTO #Result
FROM sys.dm_exec_requests AS r
JOIN sys.dm_exec_sessions AS s ON s.session_id = r.session_id
OUTER APPLY sys.dm_exec_sql_text(r.sql_handle) AS t
WHERE r.session_id > 50 AND r.session_id <> @@SPID AND s.is_user_process = 1
  AND (r.blocking_session_id <> 0 OR r.total_elapsed_time > 60000
       OR r.session_id IN (SELECT r2.blocking_session_id FROM sys.dm_exec_requests AS r2 WHERE r2.blocking_session_id <> 0));

SELECT * FROM #Result;
