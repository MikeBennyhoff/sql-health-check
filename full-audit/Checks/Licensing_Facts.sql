-- Facts a licensing review starts from: edition, sockets, cores, how many processors SQL Server is allowed to use (offline ones are cut off by the
-- edition limit or by affinity), virtual or physical, memory, and whether availability groups are on. The audit states facts; it does not decide licensing.
-- Read-only.
-- SUMMARY-ROWS: 30
CREATE TABLE #Result (Property nvarchar(100), Value nvarchar(300));
INSERT INTO #Result VALUES (N'Edition', CONVERT(nvarchar(200), SERVERPROPERTY('Edition')));
INSERT INTO #Result VALUES (N'Product version', CONVERT(nvarchar(50), SERVERPROPERTY('ProductVersion')));
INSERT INTO #Result SELECT N'Logical processors visible to the machine', CONVERT(nvarchar(20), cpu_count) FROM sys.dm_os_sys_info;
INSERT INTO #Result SELECT N'Processors SQL Server can use (online)', CONVERT(nvarchar(20), COUNT(*)) FROM sys.dm_os_schedulers WHERE status = N'VISIBLE ONLINE';
INSERT INTO #Result SELECT N'Processors SQL Server cannot use (offline)', CONVERT(nvarchar(20), COUNT(*)) FROM sys.dm_os_schedulers WHERE status = N'VISIBLE OFFLINE';
INSERT INTO #Result SELECT N'Hyperthreading ratio', CONVERT(nvarchar(20), hyperthread_ratio) FROM sys.dm_os_sys_info;
IF EXISTS (SELECT 1 FROM sys.all_columns WHERE object_id = OBJECT_ID(N'sys.dm_os_sys_info') AND name = N'socket_count')
    EXEC (N'INSERT INTO #Result SELECT N''Sockets'', CONVERT(nvarchar(20), socket_count) FROM sys.dm_os_sys_info;
            INSERT INTO #Result SELECT N''Cores per socket'', CONVERT(nvarchar(20), cores_per_socket) FROM sys.dm_os_sys_info;
            INSERT INTO #Result SELECT N''NUMA nodes'', CONVERT(nvarchar(20), numa_node_count) FROM sys.dm_os_sys_info;');
IF EXISTS (SELECT 1 FROM sys.all_columns WHERE object_id = OBJECT_ID(N'sys.dm_os_sys_info') AND name = N'virtual_machine_type_desc')
    EXEC (N'INSERT INTO #Result SELECT N''Virtual or physical'', virtual_machine_type_desc FROM sys.dm_os_sys_info;');
INSERT INTO #Result SELECT N'Physical memory (GB)', CONVERT(nvarchar(20), physical_memory_kb / 1048576) FROM sys.dm_os_sys_info;
INSERT INTO #Result SELECT N'Clustered instance', CONVERT(nvarchar(10), SERVERPROPERTY('IsClustered'));
INSERT INTO #Result SELECT N'Availability groups enabled', CONVERT(nvarchar(10), SERVERPROPERTY('IsHadrEnabled'));
SELECT * FROM #Result;
