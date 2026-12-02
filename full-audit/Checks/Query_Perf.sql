-- Server-wide DMVs; plan cache since the last restart/flush
CREATE TABLE #Query_Perf (
    ServerLabel VARCHAR(200) NULL, [Server] VARCHAR(200) NULL, [Type] VARCHAR(200) NULL, DBName VARCHAR(200) NULL,
    ObjectName VARCHAR(200) NULL, DiskReads VARCHAR(200) NULL, MemoryReads VARCHAR(200) NULL, Executions VARCHAR(200) NULL,
    IO_Per_Execution VARCHAR(200) NULL, CPUTime VARCHAR(200) NULL, DiskWaitAndCPUTime VARCHAR(200) NULL,
    MemoryWrites VARCHAR(200) NULL, DateLastExecuted VARCHAR(200) NULL);

INSERT INTO #Query_Perf
SELECT TOP 10 *
FROM (
    SELECT
        @C AS C, @@SERVERNAME AS S, 'IO_Per_Execution' AS X,
        DatabaseName       = COALESCE(DB_NAME(qt.dbid), '(ad hoc)'),
        ObjectName         = COALESCE(OBJECT_SCHEMA_NAME(qt.objectid, qt.dbid) + '.' + OBJECT_NAME(qt.objectid, qt.dbid), '(ad hoc ' + CONVERT(varchar(20), qs.query_hash, 1) + ')'),
        DiskReads          = SUM(qs.total_physical_reads),
        MemoryReads        = SUM(qs.total_logical_reads),
        Executions         = SUM(qs.execution_count),
        IO_Per_Execution   = SUM((qs.total_physical_reads + qs.total_logical_reads) / qs.execution_count),
        CPUTime            = SUM(qs.total_worker_time),
        DiskWaitAndCPUTime = SUM(qs.total_elapsed_time),
        MemoryWrites       = SUM(qs.max_logical_writes),
        DateLastExecuted   = MAX(qs.last_execution_time)
    FROM sys.dm_exec_query_stats AS qs
    CROSS APPLY sys.dm_exec_sql_text(qs.sql_handle) AS qt
    WHERE LOWER(COALESCE(DB_NAME(qt.dbid), '')) NOT IN ('msdb', 'dba', 'reportserver', 'master')
    GROUP BY COALESCE(DB_NAME(qt.dbid), '(ad hoc)'),
             COALESCE(OBJECT_SCHEMA_NAME(qt.objectid, qt.dbid) + '.' + OBJECT_NAME(qt.objectid, qt.dbid), '(ad hoc ' + CONVERT(varchar(20), qs.query_hash, 1) + ')')
) T
ORDER BY IO_Per_Execution DESC;

INSERT INTO #Query_Perf
SELECT TOP 10 *
FROM (
    SELECT
        @C AS C, @@SERVERNAME AS S, 'DiskWaitAndCPUTime' AS X,
        DatabaseName       = COALESCE(DB_NAME(qt.dbid), '(ad hoc)'),
        ObjectName         = COALESCE(OBJECT_SCHEMA_NAME(qt.objectid, qt.dbid) + '.' + OBJECT_NAME(qt.objectid, qt.dbid), '(ad hoc ' + CONVERT(varchar(20), qs.query_hash, 1) + ')'),
        DiskReads          = SUM(qs.total_physical_reads),
        MemoryReads        = SUM(qs.total_logical_reads),
        Executions         = SUM(qs.execution_count),
        IO_Per_Execution   = SUM((qs.total_physical_reads + qs.total_logical_reads) / qs.execution_count),
        CPUTime            = SUM(qs.total_worker_time),
        DiskWaitAndCPUTime = SUM(qs.total_elapsed_time),
        MemoryWrites       = SUM(qs.max_logical_writes),
        DateLastExecuted   = MAX(qs.last_execution_time)
    FROM sys.dm_exec_query_stats AS qs
    CROSS APPLY sys.dm_exec_sql_text(qs.sql_handle) AS qt
    WHERE LOWER(COALESCE(DB_NAME(qt.dbid), '')) NOT IN ('msdb', 'dba', 'reportserver', 'master')
    GROUP BY COALESCE(DB_NAME(qt.dbid), '(ad hoc)'),
             COALESCE(OBJECT_SCHEMA_NAME(qt.objectid, qt.dbid) + '.' + OBJECT_NAME(qt.objectid, qt.dbid), '(ad hoc ' + CONVERT(varchar(20), qs.query_hash, 1) + ')')
) T
ORDER BY DiskWaitAndCPUTime DESC;

INSERT INTO #Query_Perf
SELECT TOP 10 *
FROM (
    SELECT
        @C AS C, @@SERVERNAME AS S, 'CPUTime' AS X,
        DatabaseName       = COALESCE(DB_NAME(qt.dbid), '(ad hoc)'),
        ObjectName         = COALESCE(OBJECT_SCHEMA_NAME(qt.objectid, qt.dbid) + '.' + OBJECT_NAME(qt.objectid, qt.dbid), '(ad hoc ' + CONVERT(varchar(20), qs.query_hash, 1) + ')'),
        DiskReads          = SUM(qs.total_physical_reads),
        MemoryReads        = SUM(qs.total_logical_reads),
        Executions         = SUM(qs.execution_count),
        IO_Per_Execution   = SUM((qs.total_physical_reads + qs.total_logical_reads) / qs.execution_count),
        CPUTime            = SUM(qs.total_worker_time),
        DiskWaitAndCPUTime = SUM(qs.total_elapsed_time),
        MemoryWrites       = SUM(qs.max_logical_writes),
        DateLastExecuted   = MAX(qs.last_execution_time)
    FROM sys.dm_exec_query_stats AS qs
    CROSS APPLY sys.dm_exec_sql_text(qs.sql_handle) AS qt
    WHERE LOWER(COALESCE(DB_NAME(qt.dbid), '')) NOT IN ('msdb', 'dba', 'reportserver', 'master')
    GROUP BY COALESCE(DB_NAME(qt.dbid), '(ad hoc)'),
             COALESCE(OBJECT_SCHEMA_NAME(qt.objectid, qt.dbid) + '.' + OBJECT_NAME(qt.objectid, qt.dbid), '(ad hoc ' + CONVERT(varchar(20), qs.query_hash, 1) + ')')
) T
ORDER BY CPUTime DESC;

SELECT * FROM #Query_Perf;
