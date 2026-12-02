-- Security B: SQL logins, password policy and expiry, last password change, and the state of the sa login.
-- Read-only.
-- SUMMARY-ROWS: 20
SELECT l.name AS LoginName, l.principal_id AS PrincipalId, l.is_disabled AS IsDisabled, l.is_policy_checked AS PolicyChecked, l.is_expiration_checked AS ExpirationChecked,
       l.create_date AS CreateDate, CONVERT(datetime, LOGINPROPERTY(l.name, 'PasswordLastSetTime')) AS PasswordLastSet,
       CONVERT(int, LOGINPROPERTY(l.name, 'IsLocked')) AS IsLocked, l.default_database_name AS DefaultDatabase,
       CASE WHEN l.sid = 0x01 AND l.is_disabled = 0 THEN N'The sa login is enabled' + CASE WHEN l.name = N'sa' THEN N' and still named sa' ELSE N' (renamed)' END
            WHEN l.is_disabled = 0 AND l.is_policy_checked = 0 THEN N'Password policy is not enforced'
            ELSE N'' END AS Finding
INTO #Result
FROM sys.sql_logins AS l
WHERE l.name NOT LIKE N'##%';

SELECT * FROM #Result;
