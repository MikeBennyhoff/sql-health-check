-- Security F: server audits, audit specifications, server triggers and the login auditing level.
-- Read-only.
-- SUMMARY-ROWS: 20
CREATE TABLE #Result (Kind nvarchar(60), Name sysname NULL, StateDesc nvarchar(60), Detail nvarchar(400));

INSERT INTO #Result SELECT N'Server audit', a.name, CASE WHEN a.is_state_enabled = 1 THEN N'Enabled' ELSE N'Disabled' END, a.type_desc + N'; on failure: ' + a.on_failure_desc FROM sys.server_audits AS a;
INSERT INTO #Result SELECT N'Server audit specification', s.name, CASE WHEN s.is_state_enabled = 1 THEN N'Enabled' ELSE N'Disabled' END, N'' FROM sys.server_audit_specifications AS s;
INSERT INTO #Result SELECT N'Server trigger', t.name, CASE WHEN t.is_disabled = 1 THEN N'Disabled' ELSE N'Enabled' END, t.type_desc FROM sys.server_triggers AS t;

DECLARE @al int, @m nvarchar(2000);
BEGIN TRY
    EXEC master.dbo.xp_instance_regread N'HKEY_LOCAL_MACHINE', N'Software\Microsoft\MSSQLServer\MSSQLServer', N'AuditLevel', @al OUTPUT;
    INSERT INTO #Result VALUES (N'Login auditing', N'Audit level', CASE @al WHEN 0 THEN N'None' WHEN 1 THEN N'Successful logins only' WHEN 2 THEN N'Failed logins only' WHEN 3 THEN N'Both failed and successful logins' ELSE N'Unknown' END, N'');
END TRY
BEGIN CATCH
    SET @m = N'Login auditing level not read: ' + ERROR_MESSAGE();
    RAISERROR(N'%s', 10, 1, @m) WITH NOWAIT;
END CATCH

SELECT * FROM #Result;
