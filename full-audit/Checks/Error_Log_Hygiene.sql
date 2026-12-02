-- How many SQL Server error logs are kept, their sizes and ages.
-- Read-only.
-- SUMMARY-ROWS: 20
CREATE TABLE #Result (Kind varchar(30), Name nvarchar(100), SizeMB decimal(18, 2) NULL, LogDate datetime NULL, Detail nvarchar(300));
CREATE TABLE #logs (Archive int, LogDate datetime, LogSizeBytes bigint);
DECLARE @keep int, @m nvarchar(2000);

INSERT INTO #logs EXEC master.dbo.xp_enumerrorlogs;
INSERT INTO #Result SELECT 'Log file', CASE WHEN Archive = 0 THEN N'Current' ELSE N'Archive ' + CONVERT(nvarchar(10), Archive) END, CONVERT(decimal(18, 2), LogSizeBytes / 1048576.0), LogDate, N'' FROM #logs;
BEGIN TRY
    EXEC master.dbo.xp_instance_regread N'HKEY_LOCAL_MACHINE', N'Software\Microsoft\MSSQLServer\MSSQLServer', N'NumErrorLogs', @keep OUTPUT;
    INSERT INTO #Result VALUES ('Setting', N'Error logs kept', NULL, NULL, ISNULL(CONVERT(nvarchar(10), @keep), N'6 (default, not set)'));
END TRY
BEGIN CATCH
    SET @m = N'NumErrorLogs not read: ' + ERROR_MESSAGE();
    RAISERROR(N'%s', 10, 1, @m) WITH NOWAIT;
END CATCH

SELECT * FROM #Result;
