-- Lists every database the per-database checks could NOT read (offline, restoring, recovering, no access for this login, AG secondary not readable).
-- Without it a skipped database looks the same as a clean one.
-- SUMMARY-ROWS: 20
SELECT d.name AS DatabaseName,
       d.state_desc AS StateDesc,
       d.user_access_desc AS UserAccess,
       d.is_read_only AS IsReadOnly,
       HAS_DBACCESS(d.name) AS LoginHasAccess,
       CASE WHEN d.state_desc <> 'ONLINE' THEN N'not online (' + LOWER(d.state_desc) + N')'
            WHEN ISNULL(HAS_DBACCESS(d.name), 0) = 0 THEN N'this login cannot access it'
            ELSE N'' END AS WhyNotAudited
FROM sys.databases AS d
WHERE d.state_desc <> 'ONLINE' OR ISNULL(HAS_DBACCESS(d.name), 0) = 0
ORDER BY d.name;
