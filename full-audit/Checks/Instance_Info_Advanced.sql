-- SUMMARY-ROWS: 1
-- A failed registry read leaves the value NULL
-- instead of failing the check; falls back to the instance default paths when the registry value is not set.
DECLARE @DefaultData NVARCHAR(512), @DefaultLog NVARCHAR(512);

-- numa_node_count / socket_count only exist from SQL Server 2016 SP2; read them dynamically so older builds still return the rest
DECLARE @numa int = NULL, @sockets int = NULL;
BEGIN TRY
    EXEC sys.sp_executesql N'SELECT @n = numa_node_count, @s = socket_count FROM sys.dm_os_sys_info', N'@n int OUTPUT, @s int OUTPUT', @n = @numa OUTPUT, @s = @sockets OUTPUT;
END TRY
BEGIN CATCH
END CATCH

BEGIN TRY
    EXEC master.dbo.xp_instance_regread N'HKEY_LOCAL_MACHINE', N'Software\Microsoft\MSSQLServer\MSSQLServer', N'DefaultData', @DefaultData OUTPUT;
END TRY
BEGIN CATCH
END CATCH
BEGIN TRY
    EXEC master.dbo.xp_instance_regread N'HKEY_LOCAL_MACHINE', N'Software\Microsoft\MSSQLServer\MSSQLServer', N'DefaultLog', @DefaultLog OUTPUT;
END TRY
BEGIN CATCH
END CATCH

SELECT
    @ServerLabel AS ServerLabel,
    @@SERVERNAME AS ServerName,
    GETDATE() AS CaptureDate,
    SERVERPROPERTY('MachineName') AS [Machine Name],
    SERVERPROPERTY('ServerName') AS [Server Name],
    SERVERPROPERTY('InstanceName') AS [Instance Name],
    SERVERPROPERTY('Edition') AS [Edition],
    SERVERPROPERTY('ProductLevel') AS [Product Level],
    SERVERPROPERTY('ProductVersion') AS [Product Version],
    SERVERPROPERTY('EngineEdition') AS [Engine Edition],
    SERVERPROPERTY('Collation') AS [Server Collation],
    SERVERPROPERTY('IsClustered') AS [Is Clustered],
    SERVERPROPERTY('IsFullTextInstalled') AS [Full Text Installed],
    SERVERPROPERTY('IsIntegratedSecurityOnly') AS [Windows Auth Only],
    (SELECT value_in_use FROM sys.configurations WHERE name = 'min server memory (MB)') AS [Min Server Memory (MB)],
    (SELECT value_in_use FROM sys.configurations WHERE name = 'max server memory (MB)') AS [Max Server Memory (MB)],
    (SELECT value_in_use FROM sys.configurations WHERE name = 'max degree of parallelism') AS [Max Degree of Parallelism],
    (SELECT value_in_use FROM sys.configurations WHERE name = 'cost threshold for parallelism') AS [Cost Threshold for Parallelism],
    (SELECT value_in_use FROM sys.configurations WHERE name = 'remote query timeout (s)') AS [Remote Query Timeout (s)],
    (SELECT value_in_use FROM sys.configurations WHERE name = 'user connections') AS [User Connections],
    (SELECT cpu_count FROM sys.dm_os_sys_info) AS [CPU Count],
    (SELECT hyperthread_ratio FROM sys.dm_os_sys_info) AS [Hyperthread Ratio],
    (SELECT scheduler_count FROM sys.dm_os_sys_info) AS [Scheduler Count],
    @numa AS [NUMA Node Count],
    @sockets AS [Socket Count],
    (SELECT physical_memory_kb / 1024 FROM sys.dm_os_sys_info) AS [Physical Memory (MB)],
    (SELECT virtual_memory_kb / 1024 FROM sys.dm_os_sys_info) AS [Virtual Memory (MB)],
    COALESCE(@DefaultData, CAST(SERVERPROPERTY('InstanceDefaultDataPath') AS NVARCHAR(512))) AS [Default Data Path],
    COALESCE(@DefaultLog,  CAST(SERVERPROPERTY('InstanceDefaultLogPath')  AS NVARCHAR(512))) AS [Default Log Path];
