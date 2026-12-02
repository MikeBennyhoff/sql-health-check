-- Deadlocks per day from the system_health event session (ring buffer; it holds only the most recent events).
-- Read-only.
-- SUMMARY-ROWS: 20
CREATE TABLE #Result (EventDate date, DeadlockCount int, FirstSeen datetime, LastSeen datetime);

DECLARE @x xml, @m nvarchar(2000);
SELECT @x = CAST(t.target_data AS xml)
FROM sys.dm_xe_sessions AS s
JOIN sys.dm_xe_session_targets AS t ON t.event_session_address = s.address
WHERE s.name = N'system_health' AND t.target_name = N'ring_buffer';

IF @x IS NULL
BEGIN
    SET @m = N'The system_health event session or its ring buffer is not available, so deadlocks were not counted.';
    RAISERROR(N'%s', 10, 1, @m) WITH NOWAIT;
END
ELSE
    INSERT INTO #Result
    SELECT CONVERT(date, d.ts), COUNT(*), MIN(d.ts), MAX(d.ts)
    FROM (SELECT DATEADD(MINUTE, DATEDIFF(MINUTE, GETUTCDATE(), GETDATE()), n.x.value('(@timestamp)[1]', 'datetime2')) AS ts
          FROM @x.nodes('RingBufferTarget/event[@name="xml_deadlock_report"]') AS n(x)) AS d
    GROUP BY CONVERT(date, d.ts);

SELECT * FROM #Result;
