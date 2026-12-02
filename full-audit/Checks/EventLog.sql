-- Needs sysadmin: xp_readerrorlog
-- Returns the newest 5000 matching lines of the current error log.
-- Lines that mention a failure / error / corruption are always kept: excluding "BACKUP DATABASE" and "DBCC"
-- would also remove "BACKUP failed to complete" and "DBCC CHECKDB found N errors".
CREATE TABLE #EventLog1 (
    LogDate DATETIME,
    ProcessInfo NVARCHAR(100),
    [Text] NVARCHAR(MAX)
);

INSERT INTO #EventLog1
EXEC master.dbo.xp_readerrorlog 0, 1, NULL, NULL, NULL, NULL, N'DESC';

SELECT TOP (5000)
    @C AS ServerLabel,
    @@SERVERNAME AS ServerName,
    GETDATE() AS CaptureDate,
    LogDate, ProcessInfo, [Text]
FROM #EventLog1
WHERE [Text] LIKE '%fail%' OR [Text] LIKE '%error%' OR [Text] LIKE '%corrupt%' OR [Text] LIKE '%severe%'   -- never hide a failure, even if it mentions a backup or DBCC
   OR ([Text] NOT LIKE '%Log was backed up%'
  AND [Text] NOT LIKE '%Database backed up%'
  AND [Text] NOT LIKE '%BACKUP DATABASE%'
  AND [Text] NOT LIKE '%BACKUP LOG%'
  AND [Text] NOT LIKE '%DBCC%'
  AND [Text] NOT LIKE '%CheckDB%'
  AND [Text] NOT LIKE '%I/O is frozen%'
  AND [Text] NOT LIKE '%I/O was resumed%')
ORDER BY LogDate DESC;
