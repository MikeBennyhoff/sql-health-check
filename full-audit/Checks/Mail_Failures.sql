-- Database Mail items by status in the last 7 days, and recent Database Mail errors.
-- Read-only.
-- SUMMARY-ROWS: 20
CREATE TABLE #Result (Kind varchar(30), Name nvarchar(100), Value int NULL, Detail nvarchar(400), LogDate datetime NULL);

INSERT INTO #Result
SELECT 'Mail items (7 days)', sent_status, COUNT(*), N'', MAX(send_request_date)
FROM msdb.dbo.sysmail_allitems WHERE send_request_date >= DATEADD(DAY, -7, GETDATE()) GROUP BY sent_status;

INSERT INTO #Result
SELECT TOP (10) 'Mail error', event_type, NULL, LEFT(description, 400), log_date
FROM msdb.dbo.sysmail_event_log WHERE event_type = 'error' AND log_date >= DATEADD(DAY, -7, GETDATE()) ORDER BY log_date DESC;

SELECT * FROM #Result;
