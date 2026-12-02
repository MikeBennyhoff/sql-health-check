-- AG check 10a: Database Replica and Availability Replica performance counters.
-- Per-second counters are cumulative in SQL Server, so two samples 5 seconds apart give the rate. Adds about 5 seconds per server.
CREATE TABLE #s1 (object_name nvarchar(128), counter_name nvarchar(128), instance_name nvarchar(128), cntr_value bigint, cntr_type int);
CREATE TABLE #s2 (object_name nvarchar(128), counter_name nvarchar(128), instance_name nvarchar(128), cntr_value bigint, cntr_type int);

INSERT INTO #s1
SELECT RTRIM(object_name), RTRIM(counter_name), RTRIM(instance_name), cntr_value, cntr_type
FROM sys.dm_os_performance_counters
WHERE object_name LIKE N'%:Database Replica%' OR object_name LIKE N'%:Availability Replica%';

DECLARE @t0 datetime2(3) = SYSDATETIME();
WAITFOR DELAY '00:00:05';

INSERT INTO #s2
SELECT RTRIM(object_name), RTRIM(counter_name), RTRIM(instance_name), cntr_value, cntr_type
FROM sys.dm_os_performance_counters
WHERE object_name LIKE N'%:Database Replica%' OR object_name LIKE N'%:Availability Replica%';

DECLARE @secs decimal(10,3) = DATEDIFF(MILLISECOND, @t0, SYSDATETIME()) / 1000.0;

SELECT b.object_name AS ObjectName,
       b.counter_name AS CounterName,
       b.instance_name AS InstanceName,
       b.cntr_value AS RawValue,
       CASE WHEN b.cntr_type = 272696576 THEN CAST((b.cntr_value - a.cntr_value) / NULLIF(@secs, 0) AS decimal(38,2))
            ELSE CAST(b.cntr_value AS decimal(38,2)) END AS Value,
       CASE WHEN b.cntr_type = 272696576 THEN N'per second (5 s sample)' ELSE N'instant / cumulative' END AS ValueKind
INTO #Result
FROM #s2 AS b
LEFT JOIN #s1 AS a ON a.object_name = b.object_name AND a.counter_name = b.counter_name AND a.instance_name = b.instance_name;

SELECT * FROM #Result;
