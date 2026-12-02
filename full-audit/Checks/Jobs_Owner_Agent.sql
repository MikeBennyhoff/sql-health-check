-- Agent jobs whose owner login no longer exists, and the state of the Agent service.
-- Read-only.
-- SUMMARY-ROWS: 20
CREATE TABLE #Result (Kind varchar(30), Name nvarchar(200), Detail nvarchar(400));

INSERT INTO #Result
SELECT 'Job owner missing', j.name, N'Owner SID ' + CONVERT(nvarchar(100), j.owner_sid, 1) + N' has no login'
FROM msdb.dbo.sysjobs AS j WHERE SUSER_SNAME(j.owner_sid) IS NULL;

INSERT INTO #Result
SELECT 'Agent service', servicename, status_desc + N'; ' + startup_type_desc + N'; ' + ISNULL(service_account, N'')
FROM sys.dm_server_services WHERE servicename LIKE N'SQL Server Agent%';

SELECT * FROM #Result;
