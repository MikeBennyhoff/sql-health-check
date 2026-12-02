-- AG drift 2 of 6: server logins. A login with a different SID on each replica becomes an orphaned user after a failover.
-- DRIFT-KEY: LoginName
-- DRIFT-COMPARE: LoginType,IsDisabled,SidHex,IsSysadmin
SELECT sp.name AS LoginName,
       sp.type_desc AS LoginType,
       sp.is_disabled AS IsDisabled,
       sp.default_database_name AS DefaultDatabase,
       CONVERT(varchar(100), sp.sid, 1) AS SidHex,
       ISNULL(IS_SRVROLEMEMBER(N'sysadmin', sp.name), 0) AS IsSysadmin
INTO #Result
FROM sys.server_principals AS sp
WHERE sp.type IN ('S', 'U', 'G', 'C', 'K')
  AND sp.name NOT LIKE N'##%'
  AND sp.name NOT LIKE N'NT SERVICE\%'
  AND sp.name NOT LIKE N'NT AUTHORITY\%';

SELECT * FROM #Result;
