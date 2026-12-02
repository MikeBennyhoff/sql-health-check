-- SQL Server Agent jobs that never run, jobs with no active schedule, and jobs that ran at the same time as another job (or as a previous run of
-- themselves) in the last 7 days. Overlap is only looked at for runs of a minute or longer. Read-only.
-- SUMMARY-ROWS: 30
CREATE TABLE #Result (Kind varchar(40), JobName sysname, OtherJob sysname NULL, Detail nvarchar(400));

-- Enabled and old enough to have run, but no run recorded
INSERT INTO #Result
SELECT 'Never run', j.name, NULL, N'Enabled, created ' + CONVERT(nvarchar(20), j.date_created, 120) + N', no run in the history'
FROM msdb.dbo.sysjobs AS j
WHERE j.enabled = 1 AND j.date_created < DATEADD(DAY, -7, GETDATE())
  AND NOT EXISTS (SELECT 1 FROM msdb.dbo.sysjobhistory AS h WHERE h.job_id = j.job_id AND h.step_id = 0);

-- Enabled, but nothing starts it on a timer (it may be started by another job, an alert or by hand)
INSERT INTO #Result
SELECT 'No active schedule', j.name, NULL, N'Enabled, but no enabled schedule is attached'
FROM msdb.dbo.sysjobs AS j
WHERE j.enabled = 1
  AND NOT EXISTS (SELECT 1 FROM msdb.dbo.sysjobschedules AS js JOIN msdb.dbo.sysschedules AS s ON s.schedule_id = js.schedule_id WHERE js.job_id = j.job_id AND s.enabled = 1);

-- Runs that overlapped
CREATE TABLE #runs (job_id uniqueidentifier, instance_id int, st datetime, en datetime);
INSERT INTO #runs
SELECT h.job_id, h.instance_id, msdb.dbo.agent_datetime(h.run_date, h.run_time),
       DATEADD(SECOND, (h.run_duration / 10000) * 3600 + ((h.run_duration / 100) % 100) * 60 + (h.run_duration % 100), msdb.dbo.agent_datetime(h.run_date, h.run_time))
FROM msdb.dbo.sysjobhistory AS h
WHERE h.step_id = 0 AND h.run_date >= CONVERT(int, CONVERT(char(8), DATEADD(DAY, -7, GETDATE()), 112))
  AND h.run_duration >= 100 AND h.run_date > 19900101;

INSERT INTO #Result
SELECT TOP (25) 'Overlap', ja.name, CASE WHEN a.job_id = b.job_id THEN NULL ELSE jb.name END,
       CONVERT(nvarchar(10), COUNT(*)) + CASE WHEN a.job_id = b.job_id THEN N' time(s) a run started while the previous run was still going' ELSE N' time(s) ran at the same time as ' + jb.name END
FROM #runs AS a
JOIN #runs AS b ON a.st < b.en AND b.st < a.en AND (a.job_id < b.job_id OR (a.job_id = b.job_id AND a.instance_id < b.instance_id))
JOIN msdb.dbo.sysjobs AS ja ON ja.job_id = a.job_id
JOIN msdb.dbo.sysjobs AS jb ON jb.job_id = b.job_id
GROUP BY ja.name, jb.name, a.job_id, b.job_id
ORDER BY COUNT(*) DESC;

SELECT * FROM #Result ORDER BY Kind, JobName;
