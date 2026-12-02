-- Host and edition facts, other SQL Server services installed (reporting, integration, analysis, other instances).
-- Read-only.
-- SUMMARY-ROWS: 20
CREATE TABLE #Result (Kind varchar(30), Name nvarchar(200), Value nvarchar(400));
CREATE TABLE #k ([Key] nvarchar(256));

INSERT INTO #Result SELECT 'Server', N'Edition', CONVERT(nvarchar(200), SERVERPROPERTY('Edition'));
INSERT INTO #Result SELECT 'Server', N'Product version', CONVERT(nvarchar(50), SERVERPROPERTY('ProductVersion')) + N' ' + CONVERT(nvarchar(50), SERVERPROPERTY('ProductLevel'));
INSERT INTO #Result SELECT 'Server', N'Clustered instance', CONVERT(nvarchar(10), SERVERPROPERTY('IsClustered'));
INSERT INTO #Result SELECT 'Server', N'Availability groups enabled', CONVERT(nvarchar(10), SERVERPROPERTY('IsHadrEnabled'));
INSERT INTO #Result SELECT 'Host', N'Logical processors', CONVERT(nvarchar(10), cpu_count) FROM sys.dm_os_sys_info;
INSERT INTO #Result SELECT 'Host', N'Physical memory (MB)', CONVERT(nvarchar(30), physical_memory_kb / 1024) FROM sys.dm_os_sys_info;
IF EXISTS (SELECT 1 FROM sys.all_columns WHERE object_id = OBJECT_ID(N'sys.dm_os_sys_info') AND name = N'virtual_machine_type_desc')
    EXEC (N'INSERT INTO #Result SELECT ''Host'', N''Virtualization'', virtual_machine_type_desc FROM sys.dm_os_sys_info');

DECLARE @m nvarchar(2000);
BEGIN TRY
    INSERT INTO #k EXEC master.dbo.xp_regenumkeys N'HKEY_LOCAL_MACHINE', N'SYSTEM\CurrentControlSet\Services';
    INSERT INTO #Result
    SELECT 'Service installed', [Key],
           CASE WHEN [Key] LIKE N'MsDtsServer%' THEN N'Integration Services' WHEN [Key] LIKE N'ReportServer%' THEN N'Reporting Services'
                WHEN [Key] LIKE N'MSSQLServerOLAPService%' OR [Key] LIKE N'MSOLAP%' THEN N'Analysis Services' WHEN [Key] = N'SQLBrowser' THEN N'SQL Browser'
                WHEN [Key] = N'MSSQLSERVER' OR [Key] LIKE N'MSSQL$%' THEN N'Database engine instance' WHEN [Key] = N'SQLSERVERAGENT' OR [Key] LIKE N'SQLAgent$%' THEN N'SQL Server Agent'
                WHEN [Key] LIKE N'MSSQLFDLauncher%' THEN N'Full-text filter daemon' WHEN [Key] LIKE N'SQLTELEMETRY%' THEN N'Telemetry' ELSE N'' END
    FROM #k
    WHERE [Key] LIKE N'MsDtsServer%' OR [Key] LIKE N'ReportServer%' OR [Key] LIKE N'MSSQLServerOLAPService%' OR [Key] LIKE N'MSOLAP%' OR [Key] = N'SQLBrowser'
       OR [Key] = N'MSSQLSERVER' OR [Key] LIKE N'MSSQL$%' OR [Key] = N'SQLSERVERAGENT' OR [Key] LIKE N'SQLAgent$%' OR [Key] LIKE N'MSSQLFDLauncher%' OR [Key] LIKE N'SQLTELEMETRY%';
END TRY
BEGIN CATCH
    SET @m = N'Installed services not read: ' + ERROR_MESSAGE();
    RAISERROR(N'%s', 10, 1, @m) WITH NOWAIT;
END CATCH

SELECT * FROM #Result;
