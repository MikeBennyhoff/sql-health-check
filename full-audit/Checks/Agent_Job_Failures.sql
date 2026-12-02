-- Every Agent job: enabled, has an enabled schedule, runs and failures in the last 7 days, the last failing step message.
-- Read-only.
-- SUMMARY-ROWS: 20
SELECT j.name AS JobName, j.enabled AS IsEnabled,
       CASE WHEN EXISTS (SELECT 1 FROM msdb.dbo.sysjobschedules AS js JOIN msdb.dbo.sysschedules AS s ON s.schedule_id = js.schedule_id
                         WHERE js.job_id = j.job_id AND s.enabled = 1) THEN 1 ELSE 0 END AS HasEnabledSchedule,
       (SELECT COUNT(*) FROM msdb.dbo.sysjobhistory AS h WHERE h.job_id = j.job_id AND h.step_id = 0
           AND msdb.dbo.agent_datetime(h.run_date, h.run_time) >= DATEADD(DAY, -7, GETDATE())) AS Runs7d,
       (SELECT COUNT(*) FROM msdb.dbo.sysjobhistory AS h WHERE h.job_id = j.job_id AND h.step_id = 0 AND h.run_status = 0
           AND msdb.dbo.agent_datetime(h.run_date, h.run_time) >= DATEADD(DAY, -7, GETDATE())) AS Failures7d,
       (SELECT MAX(msdb.dbo.agent_datetime(h.run_date, h.run_time)) FROM msdb.dbo.sysjobhistory AS h
           WHERE h.job_id = j.job_id AND h.step_id = 0 AND h.run_status = 0) AS LastFailure,
       (SELECT TOP (1) LEFT(h.message, 400) FROM msdb.dbo.sysjobhistory AS h WHERE h.job_id = j.job_id AND h.step_id > 0 AND h.run_status = 0
           ORDER BY h.instance_id DESC) AS LastFailureMessage
INTO #Result
FROM msdb.dbo.sysjobs AS j;

SELECT * FROM #Result;
