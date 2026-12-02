-- [Owner Is sa] marks the jobs that sa owns.
-- "sa" is identified by its SID (0x01), so it is still found if the account was renamed.
SELECT
    @ServerLabel AS ServerLabel,
    @@SERVERNAME AS ServerName,
    GETDATE() AS CaptureDate,
    j.name AS [Job Name],
    SUSER_SNAME(j.owner_sid) AS [Job Owner],
    CASE WHEN j.owner_sid = 0x01 THEN 'Yes' ELSE 'No' END AS [Owner Is sa]
FROM msdb.dbo.sysjobs j;
