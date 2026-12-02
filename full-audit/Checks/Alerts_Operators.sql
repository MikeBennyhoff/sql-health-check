-- Agent alerts for severity 19-25 and errors 823/824/825, operators, and Database Mail profiles.
-- Read-only.
-- SUMMARY-ROWS: 20
CREATE TABLE #Result (Kind varchar(30), Name nvarchar(200), IsEnabled bit NULL, Notified bit NULL, Detail nvarchar(400));

INSERT INTO #Result
SELECT 'Alert', a.name, a.enabled, CASE WHEN a.has_notification > 0 THEN 1 ELSE 0 END,
       CASE WHEN a.message_id <> 0 THEN N'Error ' + CONVERT(nvarchar(10), a.message_id) ELSE N'Severity ' + CONVERT(nvarchar(10), a.severity) END
FROM msdb.dbo.sysalerts AS a;

INSERT INTO #Result
SELECT 'Operator', o.name, o.enabled, NULL, ISNULL(NULLIF(o.email_address, N''), N'(no email address)')
FROM msdb.dbo.sysoperators AS o;

INSERT INTO #Result
SELECT 'Expected alert', e.what, NULL,
       CASE WHEN EXISTS (SELECT 1 FROM msdb.dbo.sysalerts AS a WHERE a.enabled = 1 AND a.has_notification > 0
                           AND ((e.sev <> 0 AND a.severity = e.sev AND a.message_id = 0) OR (e.msg <> 0 AND a.message_id = e.msg))) THEN 1 ELSE 0 END,
       N'An enabled alert that notifies an operator'
FROM (VALUES (N'Severity 19', 19, 0), (N'Severity 20', 20, 0), (N'Severity 21', 21, 0), (N'Severity 22', 22, 0), (N'Severity 23', 23, 0),
             (N'Severity 24', 24, 0), (N'Severity 25', 25, 0), (N'Error 823', 0, 823), (N'Error 824', 0, 824), (N'Error 825', 0, 825)) AS e(what, sev, msg);

INSERT INTO #Result
SELECT 'Database Mail profile', p.name, NULL, NULL, ISNULL(p.description, N'')
FROM msdb.dbo.sysmail_profile AS p;

SELECT * FROM #Result;
