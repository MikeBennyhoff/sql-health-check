-- msdb size and how much history it holds, plus the Agent history limits.
-- Read-only.
-- SUMMARY-ROWS: 20
CREATE TABLE #Result (Name nvarchar(100), Value nvarchar(100), Detail nvarchar(300));
DECLARE @n bigint, @d datetime, @v int, @m nvarchar(2000);

INSERT INTO #Result SELECT N'msdb size (MB)', CONVERT(nvarchar(30), SUM(size) / 128), N'' FROM msdb.sys.database_files;
SELECT @n = COUNT_BIG(*), @d = MIN(backup_start_date) FROM msdb.dbo.backupset;
INSERT INTO #Result VALUES (N'Backup history rows', CONVERT(nvarchar(30), @n), N'Oldest: ' + ISNULL(CONVERT(nvarchar(30), @d, 120), N'none'));
SELECT @n = COUNT_BIG(*) FROM msdb.dbo.sysjobhistory;
INSERT INTO #Result VALUES (N'Job history rows', CONVERT(nvarchar(30), @n), N'');
SELECT @n = COUNT_BIG(*), @d = MIN(restore_date) FROM msdb.dbo.restorehistory;
INSERT INTO #Result VALUES (N'Restore history rows', CONVERT(nvarchar(30), @n), N'Oldest: ' + ISNULL(CONVERT(nvarchar(30), @d, 120), N'none'));
BEGIN TRY
    SET @v = NULL; EXEC master.dbo.xp_instance_regread N'HKEY_LOCAL_MACHINE', N'SOFTWARE\Microsoft\MSSQLServer\SQLServerAgent', N'JobHistoryMaxRows', @v OUTPUT;
    INSERT INTO #Result VALUES (N'Agent job history limit (total rows)', ISNULL(CONVERT(nvarchar(20), @v), N'not set'), N'');
    SET @v = NULL; EXEC master.dbo.xp_instance_regread N'HKEY_LOCAL_MACHINE', N'SOFTWARE\Microsoft\MSSQLServer\SQLServerAgent', N'JobHistoryMaxRowsPerJob', @v OUTPUT;
    INSERT INTO #Result VALUES (N'Agent job history limit (rows per job)', ISNULL(CONVERT(nvarchar(20), @v), N'not set'), N'');
END TRY
BEGIN CATCH
    SET @m = N'Agent history limits not read: ' + ERROR_MESSAGE();
    RAISERROR(N'%s', 10, 1, @m) WITH NOWAIT;
END CATCH

SELECT * FROM #Result;
