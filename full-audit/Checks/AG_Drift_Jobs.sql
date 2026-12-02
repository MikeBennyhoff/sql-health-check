-- AG drift 3 of 6: SQL Agent jobs. Jobs are not replicated by the AG, so a job that exists only on the primary is missing after failover.
-- A hash of the steps and of the schedules is compared, not the full text.
-- DRIFT-KEY: JobName
-- DRIFT-COMPARE: IsEnabled,OwnerName,CategoryName,StepCount,StepsHash,ScheduleCount,ScheduleHash
SELECT j.name AS JobName,
       j.enabled AS IsEnabled,
       SUSER_SNAME(j.owner_sid) AS OwnerName,
       c.name AS CategoryName,
       (SELECT COUNT(*) FROM msdb.dbo.sysjobsteps AS s WHERE s.job_id = j.job_id) AS StepCount,
       CONVERT(varchar(64), HASHBYTES('SHA2_256', CAST(ISNULL((
            SELECT s.step_name + N'|' + ISNULL(s.subsystem, N'') + N'|' + ISNULL(s.command, N'') + N'|'
                   + CAST(s.on_success_action AS nvarchar(5)) + N'|' + CAST(s.on_fail_action AS nvarchar(5)) + N';'
            FROM msdb.dbo.sysjobsteps AS s
            WHERE s.job_id = j.job_id
            ORDER BY s.step_id
            FOR XML PATH(N'')), N'') AS nvarchar(max))), 2) AS StepsHash,
       (SELECT COUNT(*) FROM msdb.dbo.sysjobschedules AS js WHERE js.job_id = j.job_id) AS ScheduleCount,
       CONVERT(varchar(64), HASHBYTES('SHA2_256', CAST(ISNULL((
            SELECT CAST(ss.freq_type AS nvarchar(10)) + N'/' + CAST(ss.freq_interval AS nvarchar(10)) + N'/'
                   + CAST(ss.freq_subday_type AS nvarchar(10)) + N'/' + CAST(ss.freq_subday_interval AS nvarchar(10)) + N'/'
                   + CAST(ss.active_start_time AS nvarchar(10)) + N'/' + CAST(ss.enabled AS nvarchar(5)) + N';'
            FROM msdb.dbo.sysjobschedules AS js2
            JOIN msdb.dbo.sysschedules AS ss ON ss.schedule_id = js2.schedule_id
            WHERE js2.job_id = j.job_id
            ORDER BY ss.name
            FOR XML PATH(N'')), N'') AS nvarchar(max))), 2) AS ScheduleHash
INTO #Result
FROM msdb.dbo.sysjobs AS j
LEFT JOIN msdb.dbo.syscategories AS c ON c.category_id = j.category_id;

SELECT * FROM #Result;
