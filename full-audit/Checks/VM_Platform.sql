-- Is the server a VMware virtual machine, and do its SQL Server and Windows settings follow VMware's guidance for SQL Server (VMware drivers, memory formula, parallelism, file placement).
-- Read-only. The 64 KB drive block size, VMware memory reservation and ballooning cannot be read from T-SQL; check those in Windows and VMware.
-- SUMMARY-ROWS: 30
CREATE TABLE #Result (Setting nvarchar(100), Value nvarchar(400), Finding nvarchar(400));

DECLARE @v nvarchar(400), @mfg nvarchar(200), @prod nvarchar(200), @m nvarchar(2000);
DECLARE @isVmware bit = 0, @virt nvarchar(60) = N'not reported';

BEGIN TRY
    EXEC master.dbo.xp_regread N'HKEY_LOCAL_MACHINE', N'HARDWARE\DESCRIPTION\System\BIOS', N'SystemManufacturer', @mfg OUTPUT;
    EXEC master.dbo.xp_regread N'HKEY_LOCAL_MACHINE', N'HARDWARE\DESCRIPTION\System\BIOS', N'SystemProductName', @prod OUTPUT;
END TRY
BEGIN CATCH
    SET @m = N'Machine make not read: ' + ERROR_MESSAGE();
    RAISERROR(N'%s', 10, 1, @m) WITH NOWAIT;
END CATCH
IF EXISTS (SELECT 1 FROM sys.all_columns WHERE object_id = OBJECT_ID(N'sys.dm_os_sys_info') AND name = N'virtualization_type_desc')
    EXEC sp_executesql N'SELECT @x = virtualization_type_desc FROM sys.dm_os_sys_info', N'@x nvarchar(60) OUTPUT', @x = @virt OUTPUT;
IF @mfg LIKE N'VMware%' SET @isVmware = 1;

INSERT INTO #Result VALUES (N'Platform', ISNULL(@mfg, N'not readable') + N' / ' + ISNULL(@prod, N'not readable') + N' (SQL Server reports: ' + @virt + N')', N'');

IF @isVmware = 1
BEGIN
    -- VMware drivers, from the Windows service registry keys
    DECLARE @drv TABLE (Name nvarchar(30), Label nvarchar(100), IfMissing nvarchar(300));
    INSERT INTO @drv VALUES
        (N'VMTools',        N'VMware Tools service',        N'VMware Tools is not installed: the balloon driver, time sync and the paravirtual drivers are missing'),
        (N'pvscsi',         N'PVSCSI driver installed (whether the disks use it is not checked)', N'No paravirtual SCSI driver: the disks use a slower virtual controller'),
        (N'vmxnet3ndis6',   N'VMXNET3 network driver',       N'No VMXNET3 driver: the network adapter is a slower virtual type'),
        (N'vmmemctl',       N'VMware balloon driver',        N'');
    -- list the service keys once: reading a key that does not exist prints a registry error the runner counts as a warning
    DECLARE @svcKeys TABLE (KeyName nvarchar(256));
    BEGIN TRY
        INSERT INTO @svcKeys EXEC master.sys.xp_regenumkeys N'HKEY_LOCAL_MACHINE', N'SYSTEM\CurrentControlSet\Services';
    END TRY
    BEGIN CATCH
        SET @m = N'Service list not read: ' + ERROR_MESSAGE();
        RAISERROR(N'%s', 10, 1, @m) WITH NOWAIT;
    END CATCH
    DECLARE @dn nvarchar(30), @dl nvarchar(100), @di nvarchar(300), @start int, @have bit, @key nvarchar(200);
    DECLARE dc CURSOR LOCAL FAST_FORWARD FOR SELECT Name, Label, IfMissing FROM @drv;
    OPEN dc; FETCH NEXT FROM dc INTO @dn, @dl, @di;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SET @start = NULL;
        SET @have = CASE WHEN EXISTS (SELECT 1 FROM @svcKeys WHERE KeyName = @dn) THEN 1 ELSE 0 END;
        IF @have = 1
        BEGIN
            BEGIN TRY
                SET @key = N'SYSTEM\CurrentControlSet\Services\' + @dn;
                EXEC master.dbo.xp_regread N'HKEY_LOCAL_MACHINE', @key, N'Start', @start OUTPUT;
            END TRY
            BEGIN CATCH
                SET @start = NULL;
            END CATCH
        END
        INSERT INTO #Result VALUES (@dl,
            CASE WHEN @have = 0 THEN N'not found' WHEN @start IS NULL THEN N'present' ELSE N'present (start type ' + CONVERT(nvarchar(5), @start) + N')' END,
            CASE WHEN @have = 0 THEN @di ELSE N'' END);
        FETCH NEXT FROM dc INTO @dn, @dl, @di;
    END
    CLOSE dc; DEALLOCATE dc;
END
ELSE
BEGIN
    INSERT INTO #Result VALUES (N'VMware checks', N'not applicable', N'');
END

-- CPU and NUMA as SQL Server sees them
DECLARE @cpu int, @workers int, @physMB bigint, @nodeCores int;
SELECT @cpu = cpu_count, @workers = max_workers_count, @physMB = physical_memory_kb / 1024 FROM sys.dm_os_sys_info;
SELECT @nodeCores = MAX(online_scheduler_count) FROM sys.dm_os_nodes WHERE node_state_desc NOT LIKE N'%DAC%';
INSERT INTO #Result VALUES (N'CPU and NUMA', CONVERT(nvarchar(10), @cpu) + N' logical CPUs; '
    + CONVERT(nvarchar(10), (SELECT COUNT(*) FROM sys.dm_os_nodes WHERE node_state_desc NOT LIKE N'%DAC%')) + N' NUMA node(s); up to ' + CONVERT(nvarchar(10), @nodeCores) + N' CPUs per node', N'');

-- max / min server memory against VMware's formula: VM memory - thread stack - OS (1 GB per 4 cores) - about 256 MB overhead
DECLARE @maxMB bigint = (SELECT CONVERT(bigint, value_in_use) FROM sys.configurations WHERE name = N'max server memory (MB)');
DECLARE @minMB bigint = (SELECT CONVERT(bigint, value_in_use) FROM sys.configurations WHERE name = N'min server memory (MB)');
DECLARE @ceiling bigint = @physMB - (CONVERT(bigint, @workers) * 2) - (@cpu / 4) * 1024 - 256;
INSERT INTO #Result VALUES (N'Max server memory against the VMware formula', CASE WHEN @maxMB >= 2147483647 THEN N'not set (unlimited)' ELSE CONVERT(nvarchar(30), @maxMB) + N' MB set' END + N'; formula ceiling about ' + CONVERT(nvarchar(30), @ceiling) + N' MB',
    CASE WHEN @maxMB < 2147483647 AND @maxMB > @ceiling THEN N'Above the formula: leaves too little for the operating system, worker thread stacks and VM overhead' ELSE N'' END);
INSERT INTO #Result VALUES (N'Min server memory', CONVERT(nvarchar(30), @minMB) + N' MB', N'');

-- parallelism and ad hoc plans
DECLARE @maxdop int = (SELECT CONVERT(int, value_in_use) FROM sys.configurations WHERE name = N'max degree of parallelism');
DECLARE @ctfp int = (SELECT CONVERT(int, value_in_use) FROM sys.configurations WHERE name = N'cost threshold for parallelism');
DECLARE @adhoc int = (SELECT CONVERT(int, value_in_use) FROM sys.configurations WHERE name = N'optimize for ad hoc workloads');
DECLARE @mdLimit int = CASE WHEN @nodeCores > 8 THEN 8 ELSE @nodeCores END;
INSERT INTO #Result VALUES (N'MAXDOP', CONVERT(nvarchar(10), @maxdop) + N' (CPUs per NUMA node: ' + CONVERT(nvarchar(10), @nodeCores) + N')',
    CASE WHEN @maxdop = 0 AND @cpu > 8 THEN N'0 lets one query use every CPU; use the CPUs in one NUMA node, no more than 8'
         WHEN @maxdop > @mdLimit THEN N'Above the CPUs in one NUMA node (or 8); use no more than ' + CONVERT(nvarchar(10), @mdLimit)
         WHEN @maxdop = 1 AND @cpu > 1 THEN N'1 turns parallel plans off completely; raise the cost threshold instead' ELSE N'' END);
INSERT INTO #Result VALUES (N'Cost threshold for parallelism', CONVERT(nvarchar(10), @ctfp), CASE WHEN @ctfp < 40 THEN N'Low: the usual starting point is about 50, then measure' ELSE N'' END);
INSERT INTO #Result VALUES (N'Optimize for ad hoc workloads', CASE WHEN @adhoc = 1 THEN N'On' ELSE N'Off' END, CASE WHEN @adhoc = 0 THEN N'Off: single-use queries fill the plan cache' ELSE N'' END);

-- page file, approximate: commit limit minus physical memory
BEGIN TRY
    DECLARE @pfGB decimal(10,1) = (SELECT CONVERT(decimal(10,1), (total_page_file_kb - total_physical_memory_kb) / 1048576.0) FROM sys.dm_os_sys_memory);
    INSERT INTO #Result VALUES (N'Page file (approximate)', CONVERT(nvarchar(20), @pfGB) + N' GB (VMware guidance: a fixed 8 GB)', N'');
END TRY
BEGIN CATCH
    SET @m = N'Page file not read: ' + ERROR_MESSAGE();
    RAISERROR(N'%s', 10, 1, @m) WITH NOWAIT;
END CATCH

-- file placement: data and log on the same drive, tempdb sharing, user files on the Windows drive
DECLARE @sysDrive nvarchar(10) = NULL;
BEGIN TRY
    DECLARE @root nvarchar(400);
    EXEC master.dbo.xp_regread N'HKEY_LOCAL_MACHINE', N'SOFTWARE\Microsoft\Windows NT\CurrentVersion', N'SystemRoot', @root OUTPUT;
    SET @sysDrive = LEFT(@root, 3);
END TRY
BEGIN CATCH
    SET @sysDrive = NULL;
END CATCH

CREATE TABLE #F (DbId int, DbName sysname, TypeDesc nvarchar(60), Mount nvarchar(512));
BEGIN TRY
    INSERT INTO #F
    SELECT mf.database_id, DB_NAME(mf.database_id), mf.type_desc, v.volume_mount_point
    FROM sys.master_files AS mf
    CROSS APPLY sys.dm_os_volume_stats(mf.database_id, mf.file_id) AS v;
END TRY
BEGIN CATCH
    SET @m = N'Drive of each file not read: ' + ERROR_MESSAGE();
    RAISERROR(N'%s', 10, 1, @m) WITH NOWAIT;
END CATCH

DECLARE @shared nvarchar(max) = N'';
SELECT @shared = @shared + DbName + N', '
FROM (SELECT DISTINCT d.DbName FROM #F d JOIN #F l ON l.DbId = d.DbId AND l.TypeDesc = N'LOG' AND l.Mount = d.Mount
      WHERE d.TypeDesc = N'ROWS' AND d.DbId > 4) x;
INSERT INTO #Result VALUES (N'Databases with data and log on the same drive', CASE WHEN @shared = N'' THEN N'none' ELSE LEFT(@shared, LEN(@shared) - 1) END,
    CASE WHEN @shared <> N'' THEN N'A busy log and busy data on one drive compete for the same disk queue' ELSE N'' END);

DECLARE @tshare nvarchar(max) = N'';
SELECT @tshare = @tshare + Mount + N', '
FROM (SELECT DISTINCT t.Mount FROM #F t WHERE t.DbId = 2 AND EXISTS (SELECT 1 FROM #F o WHERE o.DbId <> 2 AND o.Mount = t.Mount)) x;
INSERT INTO #Result VALUES (N'tempdb drive shared with other databases', CASE WHEN @tshare = N'' THEN N'no' ELSE LEFT(@tshare, LEN(@tshare) - 1) END,
    CASE WHEN @tshare <> N'' THEN N'tempdb is busy; VMware guidance is a drive of its own' ELSE N'' END);

IF @sysDrive IS NOT NULL
BEGIN
    DECLARE @onsys nvarchar(max) = N'';
    SELECT @onsys = @onsys + DbName + N', ' FROM (SELECT DISTINCT DbName FROM #F WHERE DbId > 4 AND Mount = @sysDrive) x;
    INSERT INTO #Result VALUES (N'User databases on the Windows drive', CASE WHEN @onsys = N'' THEN N'none' ELSE LEFT(@onsys, LEN(@onsys) - 1) END,
        CASE WHEN @onsys <> N'' THEN N'Database files on the drive Windows runs from can fill it and stop the server' ELSE N'' END);
END

INSERT INTO #Result VALUES (N'Drive block size (64 KB)', N'not readable from T-SQL', N'');

SELECT * FROM #Result;
