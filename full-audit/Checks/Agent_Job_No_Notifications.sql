SELECT
    @ServerLabel AS ServerLabel,
    @@SERVERNAME AS ServerName,
    GETDATE() AS CaptureDate,
    j.[name] AS [JobName], o.name,
    CASE
        WHEN j.[notify_level_email] = 0 THEN 'No email notification is sent.'
        WHEN j.[notify_level_email] = 1 THEN 'Email notification is sent when the job completes.'
        WHEN j.[notify_level_email] = 2 THEN 'Email notification is sent when the job fails.'
        WHEN j.[notify_level_email] = 3 THEN 'Email notification is sent when the job completes or fails.'
    END AS Notify_level,
    j.[notify_level_email],
    o.email_address
FROM msdb.dbo.sysjobs j
LEFT JOIN msdb.dbo.sysoperators o ON (j.[notify_email_operator_id] = o.[id])
WHERE j.[enabled] = 1;
