-- AG check 10b: HADR / mirroring / redo wait statistics since the last restart. IsIdleWait marks background waits that are not a problem.
SELECT w.wait_type,
       w.waiting_tasks_count,
       w.wait_time_ms,
       w.max_wait_time_ms,
       w.signal_wait_time_ms,
       CASE WHEN w.wait_type IN (N'HADR_WORK_QUEUE', N'HADR_FILESTREAM_IOMGR_IOCOMPLETION', N'HADR_NOTIFICATION_DEQUEUE',
                                 N'HADR_TIMER_TASK', N'HADR_LOGCAPTURE_WAIT', N'HADR_CLUSAPI_CALL', N'REDO_THREAD_PENDING_WORK',
                                 N'PARALLEL_REDO_WORKER_WAIT_WORK', N'PARALLEL_REDO_DRAIN_WORKER', N'DBMIRROR_EVENTS_QUEUE',
                                 N'DBMIRROR_WORKER_QUEUE', N'DBMIRRORING_CMD', N'DIRTY_PAGE_POLL')
            THEN 1 ELSE 0 END AS IsIdleWait
INTO #Result
FROM sys.dm_os_wait_stats AS w
WHERE w.wait_type LIKE N'HADR[_]%' OR w.wait_type LIKE N'DBMIRROR%' OR w.wait_type LIKE N'PARALLEL[_]REDO%'
   OR w.wait_type LIKE N'REDO[_]%' OR w.wait_type = N'DIRTY_PAGE_POLL';

SELECT * FROM #Result ORDER BY wait_time_ms DESC;
