-- Needs sysadmin: xp_readerrorlog
-- Asks xp_enumerrorlogs which error logs exist instead of probing log numbers 0-9 and swallowing the errors
-- (the probing made the batch fail with a "severe error" on a server that has fewer than 10 logs).
CREATE TABLE #IOFreezeLog (
    LogDate DATETIME,
    ProcessInfo NVARCHAR(50),
    Text NVARCHAR(MAX)
);

CREATE TABLE #Logs (Archive INT, LogDate DATETIME, LogSizeBytes BIGINT);
INSERT INTO #Logs EXEC master.dbo.xp_enumerrorlogs;

DECLARE @LogNumber INT;
DECLARE logc CURSOR LOCAL FAST_FORWARD FOR SELECT Archive FROM #Logs WHERE Archive <= 9 ORDER BY Archive;
OPEN logc;
FETCH NEXT FROM logc INTO @LogNumber;
WHILE @@FETCH_STATUS = 0
BEGIN
    BEGIN TRY
        INSERT INTO #IOFreezeLog
        EXEC master.dbo.xp_readerrorlog @LogNumber, 1, N'I/O is frozen';
    END TRY
    BEGIN CATCH
        -- ignore a log that cannot be read
    END CATCH
    FETCH NEXT FROM logc INTO @LogNumber;
END
CLOSE logc;
DEALLOCATE logc;

WITH OrderedEvents AS (
    SELECT LogDate, LEAD(LogDate) OVER (ORDER BY LogDate) AS NextLogDate
    FROM #IOFreezeLog
),
FrequencyAnalysis AS (
    SELECT LogDate, NextLogDate, DATEDIFF(MINUTE, LogDate, NextLogDate) AS MinutesBetween
    FROM OrderedEvents
    WHERE NextLogDate IS NOT NULL
)
SELECT
    MinutesBetween,
    COUNT(*) AS OccurrenceCount,
    CASE
        WHEN MinutesBetween <= 15 THEN 'Every 15 minutes or less'
        WHEN MinutesBetween <= 60 THEN 'Every hour or less'
        WHEN MinutesBetween <= 1440 THEN 'Daily or less'
        ELSE 'Less frequent'
    END AS FrequencyCategory
FROM FrequencyAnalysis
GROUP BY MinutesBetween
ORDER BY MinutesBetween;
