-- Security G: how each linked server signs in to the remote server (stored remote logins, sa).
-- Read-only.
-- SUMMARY-ROWS: 20
SELECT s.name AS LinkedServer, s.product AS Product, s.provider AS Provider,
       CASE WHEN ll.local_principal_id = 0 THEN N'(all local logins)' ELSE ISNULL(lp.name, N'(unknown)') END AS LocalLogin,
       ll.uses_self_credential AS UsesSelfCredential, ll.remote_name AS RemoteLogin,
       CASE WHEN ll.uses_self_credential = 0 AND ll.remote_name = N'sa' THEN N'Signs in to the remote server as sa'
            WHEN ll.uses_self_credential = 0 AND ll.local_principal_id = 0 THEN N'Every local login uses one stored remote login'
            WHEN ll.uses_self_credential IS NULL THEN N'No login mapping defined'
            ELSE N'' END AS Finding
INTO #Result
FROM sys.servers AS s
LEFT JOIN sys.linked_logins AS ll ON ll.server_id = s.server_id
LEFT JOIN sys.server_principals AS lp ON lp.principal_id = ll.local_principal_id
WHERE s.is_linked = 1;

SELECT * FROM #Result;
