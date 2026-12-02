-- What the server has spent its time waiting on since the last restart (or since the wait statistics were cleared).
-- Background and idle waits are left out so the list shows waits that can matter. Percentage is of the waits listed.
-- Read-only.
-- SUMMARY-ROWS: 5
SELECT w.wait_type,
       CAST(w.wait_time_ms / 1000 AS bigint)                                            AS WaitTime_Sec,
       CAST(w.wait_time_ms / 60000 AS bigint)                                           AS WaitTime_Min,
       w.waiting_tasks_count                                                            AS WaitCount,
       CAST(100.0 * w.wait_time_ms / NULLIF(SUM(w.wait_time_ms) OVER (), 0) AS decimal(6, 2)) AS Percentage
FROM sys.dm_os_wait_stats AS w
WHERE w.wait_time_ms > 0
  -- families of background threads that wait for work to arrive
  AND w.wait_type NOT LIKE N'%SLEEP%'
  AND w.wait_type NOT LIKE N'%[_]QUEUE'
  AND w.wait_type NOT LIKE N'%IDLE%'
  AND w.wait_type NOT LIKE N'XE[_]%'
  AND w.wait_type NOT LIKE N'PREEMPTIVE[_]XE%'
  AND w.wait_type NOT LIKE N'BROKER[_]%'
  AND w.wait_type NOT LIKE N'QDS[_]%'
  AND w.wait_type NOT LIKE N'PWAIT[_]%'
  AND w.wait_type NOT LIKE N'DBMIRROR%'
  AND w.wait_type NOT LIKE N'PARALLEL[_]REDO[_]%'
  AND w.wait_type NOT LIKE N'WAIT[_]XTP[_]%'
  AND w.wait_type NOT LIKE N'SQLTRACE[_]%'
  -- single background waits
  AND w.wait_type NOT IN (N'CHKPT', N'CLR_AUTO_EVENT', N'CLR_MANUAL_EVENT', N'DIRTY_PAGE_POLL', N'DISPATCHER_QUEUE_SEMAPHORE',
                          N'HADR_CLUSAPI_CALL', N'HADR_FILESTREAM_IOMGR_IOCOMPLETION', N'HADR_LOGCAPTURE_WAIT', N'HADR_TIMER_TASK',
                          N'HADR_NOTIFICATION_DEQUEUE', N'KSOURCE_WAKEUP', N'REQUEST_FOR_DEADLOCK_SEARCH', N'SNI_HTTP_ACCEPT',
                          N'SOS_WORK_DISPATCHER', N'WAITFOR')
ORDER BY w.wait_time_ms DESC;
