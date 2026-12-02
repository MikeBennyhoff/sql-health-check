-- Only job-outcome rows (step_id = 0) are counted. Counting every step row too would report one failed job
-- as 2 failures and make the totals and success rate wrong.
SELECT
    j.name AS [Job Name],
    COUNT(*) AS [Total Runs],
    SUM(CASE WHEN h.run_status = 1 THEN 1 ELSE 0 END) AS [Successful Runs],
    SUM(CASE WHEN h.run_status = 0 THEN 1 ELSE 0 END) AS [Failed Runs],
    (SUM(CASE WHEN h.run_status = 1 THEN 1 ELSE 0 END) * 100.0 / COUNT(*)) AS [Success Rate (%)]
FROM msdb.dbo.sysjobhistory h
INNER JOIN msdb.dbo.sysjobs j ON h.job_id = j.job_id
WHERE h.step_id = 0
GROUP BY j.name;
