-- Security C: the accounts SQL Server services run as.
-- Read-only.
-- SUMMARY-ROWS: 20
SELECT s.servicename AS ServiceName, s.startup_type_desc AS StartupType, s.status_desc AS StatusDesc, s.service_account AS ServiceAccount,
       s.is_clustered AS IsClustered,
       CASE WHEN s.service_account IN (N'LocalSystem', N'NT AUTHORITY\SYSTEM') THEN N'Runs as LocalSystem (full local administrator rights)'
            WHEN s.service_account LIKE N'%\Administrator' THEN N'Runs as a built-in administrator account'
            ELSE N'' END AS Finding
INTO #Result
FROM sys.dm_server_services AS s;

SELECT * FROM #Result;
