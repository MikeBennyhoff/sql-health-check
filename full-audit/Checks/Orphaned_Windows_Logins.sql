-- Windows logins whose account no longer exists or cannot be resolved (sp_validatelogins). Needs the server to reach its domain controller.
-- Read-only.
-- SUMMARY-ROWS: 20
CREATE TABLE #Result (LoginSid varchar(100), NtLogin nvarchar(256), Detail nvarchar(300));
CREATE TABLE #v ([SID] varbinary(85), [NT Login] sysname);
DECLARE @m nvarchar(2000);
BEGIN TRY
    INSERT INTO #v EXEC sys.sp_validatelogins;
    INSERT INTO #Result SELECT CONVERT(varchar(100), [SID], 1), [NT Login], N'The Windows account no longer exists or cannot be resolved' FROM #v;
END TRY
BEGIN CATCH
    SET @m = N'Windows logins were not validated: ' + ERROR_MESSAGE();
    RAISERROR(N'%s', 10, 1, @m) WITH NOWAIT;
END CATCH

SELECT * FROM #Result;
