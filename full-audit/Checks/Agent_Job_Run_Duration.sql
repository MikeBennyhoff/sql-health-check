-- SQL Agent jobs with their schedules and how long successful runs took on average (from the history still in msdb).
-- run_duration is stored as the number HHMMSS, so it is split into hours, minutes and seconds before averaging.
-- Read-only.
WITH Runs AS
(
    SELECT h.job_id,
           AVG((h.run_duration / 10000 * 3600 + h.run_duration / 100 % 100 * 60 + h.run_duration % 100) / 60.0) AS AvgRunMinutes,
           COUNT(*) AS SuccessfulRuns
    FROM msdb.dbo.sysjobhistory AS h
    WHERE h.step_id = 0 AND h.run_status = 1
    GROUP BY h.job_id
)
SELECT j.name AS JobName,
       j.enabled AS JobEnabled,
       s.name AS ScheduleName,
       CASE s.freq_type WHEN 1 THEN 'Once' WHEN 4 THEN 'Daily' WHEN 8 THEN 'Weekly' WHEN 16 THEN 'Monthly'
                        WHEN 32 THEN 'Monthly, relative' WHEN 64 THEN 'When SQL Agent starts' WHEN 128 THEN 'When the CPU is idle' END AS Frequency,
       CASE s.freq_type
            WHEN 4 THEN 'Every ' + CAST(s.freq_interval AS varchar(10)) + ' day(s)'
            WHEN 8 THEN STUFF(CASE WHEN s.freq_interval & 1 > 0 THEN ', Sun' ELSE '' END + CASE WHEN s.freq_interval & 2 > 0 THEN ', Mon' ELSE '' END
                            + CASE WHEN s.freq_interval & 4 > 0 THEN ', Tue' ELSE '' END + CASE WHEN s.freq_interval & 8 > 0 THEN ', Wed' ELSE '' END
                            + CASE WHEN s.freq_interval & 16 > 0 THEN ', Thu' ELSE '' END + CASE WHEN s.freq_interval & 32 > 0 THEN ', Fri' ELSE '' END
                            + CASE WHEN s.freq_interval & 64 > 0 THEN ', Sat' ELSE '' END, 1, 2, '')
            WHEN 16 THEN 'Day ' + CAST(s.freq_interval AS varchar(10)) + ' of the month'
            WHEN 32 THEN CASE s.freq_relative_interval WHEN 1 THEN 'First ' WHEN 2 THEN 'Second ' WHEN 4 THEN 'Third ' WHEN 8 THEN 'Fourth ' WHEN 16 THEN 'Last ' ELSE '' END
                       + CASE s.freq_interval WHEN 1 THEN 'Sunday' WHEN 2 THEN 'Monday' WHEN 3 THEN 'Tuesday' WHEN 4 THEN 'Wednesday' WHEN 5 THEN 'Thursday'
                                              WHEN 6 THEN 'Friday' WHEN 7 THEN 'Saturday' WHEN 8 THEN 'day' WHEN 9 THEN 'weekday' WHEN 10 THEN 'weekend day' ELSE '' END
       END AS RunsOn,
       CASE WHEN s.freq_type IN (4, 8, 16, 32) THEN
            CASE s.freq_subday_type WHEN 2 THEN 'Every ' + CAST(s.freq_subday_interval AS varchar(10)) + ' second(s) from '
                                    WHEN 4 THEN 'Every ' + CAST(s.freq_subday_interval AS varchar(10)) + ' minute(s) from '
                                    WHEN 8 THEN 'Every ' + CAST(s.freq_subday_interval AS varchar(10)) + ' hour(s) from '
                                    ELSE 'At ' END
            + STUFF(STUFF(RIGHT('000000' + CAST(s.active_start_time AS varchar(6)), 6), 5, 0, ':'), 3, 0, ':')
       END AS StartTime,
       CASE WHEN js.next_run_date > 0 THEN
            STUFF(STUFF(CAST(js.next_run_date AS varchar(8)), 7, 0, '-'), 5, 0, '-') + ' '
            + STUFF(STUFF(RIGHT('000000' + CAST(js.next_run_time AS varchar(6)), 6), 5, 0, ':'), 3, 0, ':')
       END AS NextRun,
       CAST(r.AvgRunMinutes AS decimal(12, 1)) AS AvgRunMinutes,
       ISNULL(r.SuccessfulRuns, 0) AS SuccessfulRuns
FROM msdb.dbo.sysjobs AS j
LEFT JOIN msdb.dbo.sysjobschedules AS js ON js.job_id = j.job_id
LEFT JOIN msdb.dbo.sysschedules AS s ON s.schedule_id = js.schedule_id
LEFT JOIN Runs AS r ON r.job_id = j.job_id
ORDER BY r.AvgRunMinutes DESC, j.name, s.name;
