-- AG drift 5 of 6: global trace flags that are switched on.
-- DRIFT-KEY: TraceFlag
-- DRIFT-COMPARE: Status,GlobalFlag
CREATE TABLE #tf (TraceFlag int, Status int, GlobalFlag int, SessionFlag int);
INSERT INTO #tf EXEC (N'DBCC TRACESTATUS(-1) WITH NO_INFOMSGS');

SELECT TraceFlag, Status, GlobalFlag, SessionFlag
INTO #Result
FROM #tf;

SELECT * FROM #Result;
