-- Security 1 of 15: database-level settings (trustworthy, cross-database chaining, auto-close, containment, page verify).
-- Read-only.
-- SUMMARY-ROWS: 20
SELECT d.name AS DatabaseName, SUSER_SNAME(d.owner_sid) AS OwnerName, d.is_trustworthy_on AS IsTrustworthyOn, d.is_db_chaining_on AS IsDbChainingOn,
       d.is_auto_close_on AS IsAutoCloseOn, d.is_auto_shrink_on AS IsAutoShrinkOn, d.page_verify_option_desc AS PageVerify,
       d.containment_desc AS Containment, d.is_read_only AS IsReadOnly,
       CASE WHEN d.is_trustworthy_on = 1 AND d.name <> N'msdb' THEN N'Trustworthy is ON (only msdb should have it)'
            WHEN d.is_db_chaining_on = 1 AND d.database_id > 4 THEN N'Cross-database ownership chaining is ON'
            WHEN d.is_auto_close_on = 1 THEN N'Auto-close is ON'
            WHEN d.containment_desc <> N'NONE' THEN N'Contained database: users can authenticate without a server login'
            ELSE N'' END AS Finding
INTO #Result
FROM sys.databases AS d
WHERE d.state_desc = 'ONLINE';

SELECT * FROM #Result;
