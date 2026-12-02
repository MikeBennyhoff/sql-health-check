-- Security A: members of the powerful server roles, and logins holding CONTROL SERVER, IMPERSONATE ANY LOGIN and similar.
-- Read-only.
-- SUMMARY-ROWS: 20
SELECT CONVERT(nvarchar(40), N'Role member') AS Kind, r.name AS RoleName, m.name AS PrincipalName, m.type_desc AS PrincipalType, m.is_disabled AS IsDisabled, CONVERT(nvarchar(200), N'') AS Permission
INTO #Result
FROM sys.server_role_members AS rm
JOIN sys.server_principals AS r ON r.principal_id = rm.role_principal_id
JOIN sys.server_principals AS m ON m.principal_id = rm.member_principal_id
WHERE r.name IN (N'sysadmin', N'securityadmin', N'serveradmin', N'setupadmin') AND m.name NOT LIKE N'##%';

INSERT INTO #Result
SELECT N'Server permission', NULL, gp.name, gp.type_desc, gp.is_disabled, sp.permission_name
FROM sys.server_permissions AS sp
JOIN sys.server_principals AS gp ON gp.principal_id = sp.grantee_principal_id
WHERE sp.state IN ('G', 'W') AND gp.name NOT LIKE N'##%' AND gp.name <> N'public'
  AND sp.permission_name IN (N'CONTROL SERVER', N'IMPERSONATE ANY LOGIN', N'ALTER ANY LOGIN', N'ALTER ANY SERVER ROLE', N'ALTER ANY CREDENTIAL', N'ALTER ANY LINKED SERVER', N'ALTER ANY ENDPOINT', N'ALTER SETTINGS', N'SHUTDOWN');

SELECT * FROM #Result;
