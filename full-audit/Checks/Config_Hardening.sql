-- Max server memory against physical memory, instant file initialization, locked pages, power plan and startup parameters.
-- Read-only.
-- SUMMARY-ROWS: 20
CREATE TABLE #Result (Setting nvarchar(100), Value nvarchar(400), Finding nvarchar(400));

DECLARE @physMB bigint = (SELECT physical_memory_kb / 1024 FROM sys.dm_os_sys_info);
DECLARE @maxMB bigint = (SELECT CONVERT(bigint, value_in_use) FROM sys.configurations WHERE name = N'max server memory (MB)');
INSERT INTO #Result VALUES (N'Max server memory (MB)', CONVERT(nvarchar(30), @maxMB) + N' of ' + CONVERT(nvarchar(30), @physMB) + N' MB installed',
    CASE WHEN @maxMB >= 2147483647 THEN N'Not set (default): SQL Server can take all the memory and starve the operating system'
         WHEN @maxMB > @physMB * 0.9 THEN N'Leaves under 10% of memory for the operating system'
         ELSE N'' END);

DECLARE @sql nvarchar(max), @v nvarchar(400), @m nvarchar(2000);
IF EXISTS (SELECT 1 FROM sys.all_columns WHERE object_id = OBJECT_ID(N'sys.dm_os_sys_info') AND name = N'sql_memory_model_desc')
BEGIN
    EXEC (N'INSERT INTO #Result SELECT N''Memory model (locked pages)'', sql_memory_model_desc, CASE WHEN sql_memory_model_desc = N''CONVENTIONAL'' THEN N''Lock pages in memory is not in use'' ELSE N'''' END FROM sys.dm_os_sys_info');
END
IF EXISTS (SELECT 1 FROM sys.all_columns WHERE object_id = OBJECT_ID(N'sys.dm_server_services') AND name = N'instant_file_initialization_enabled')
BEGIN
    EXEC (N'INSERT INTO #Result SELECT N''Instant file initialization (''+servicename+N'')'', instant_file_initialization_enabled, CASE WHEN instant_file_initialization_enabled = N''N'' AND servicename LIKE N''SQL Server (%'' THEN N''Off: data file growth and restores wait while the new space is zeroed'' ELSE N'''' END FROM sys.dm_server_services WHERE servicename LIKE N''SQL Server (%''');
END
BEGIN TRY
    SET @v = NULL;
    EXEC master.dbo.xp_regread N'HKEY_LOCAL_MACHINE', N'SYSTEM\CurrentControlSet\Control\Power\User\PowerSchemes', N'ActivePowerScheme', @v OUTPUT;
    INSERT INTO #Result VALUES (N'Windows power plan', CASE @v WHEN N'381b4222-f694-41f0-9685-ff5bb260df2e' THEN N'Balanced' WHEN N'8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c' THEN N'High performance'
        WHEN N'a1841308-3541-4fab-bc81-f71556f20b4a' THEN N'Power saver' ELSE ISNULL(@v, N'not readable') END,
        CASE WHEN @v IN (N'381b4222-f694-41f0-9685-ff5bb260df2e', N'a1841308-3541-4fab-bc81-f71556f20b4a') THEN N'Not High performance; a database server normally uses High performance' ELSE N'' END);
END TRY
BEGIN CATCH
    SET @m = N'Power plan not read: ' + ERROR_MESSAGE();
    RAISERROR(N'%s', 10, 1, @m) WITH NOWAIT;
END CATCH
DECLARE @i int = 0, @arg nvarchar(20);
WHILE @i < 12
BEGIN
    SET @arg = N'SQLArg' + CONVERT(nvarchar(5), @i); SET @v = NULL;
    BEGIN TRY
        EXEC master.dbo.xp_instance_regread N'HKEY_LOCAL_MACHINE', N'Software\Microsoft\MSSQLServer\MSSQLServer\Parameters', @arg, @v OUTPUT;
    END TRY
    BEGIN CATCH
        SET @v = NULL;
    END CATCH
    IF @v IS NOT NULL INSERT INTO #Result VALUES (N'Startup parameter ' + @arg, @v, CASE WHEN @v LIKE N'-T%' THEN N'Trace flag set at startup' WHEN @v = N'-x' THEN N'-x disables performance statistics' ELSE N'' END);
    SET @i += 1;
END

SELECT * FROM #Result;
