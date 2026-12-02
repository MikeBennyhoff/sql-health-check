-- Security E: features that widen the attack surface (xp_cmdshell, OLE Automation, CLR, ad hoc queries, chaining ...) and startup procedures.
-- Read-only.
-- SUMMARY-ROWS: 20
SELECT CONVERT(nvarchar(40), N'Setting') AS Kind, c.name AS Name, CONVERT(nvarchar(50), c.value_in_use) AS ValueInUse,
       CASE WHEN c.name = N'polybase network encryption' THEN CASE WHEN c.value_in_use = 0 THEN N'PolyBase network encryption is OFF' ELSE N'' END
            WHEN c.name IN (N'xp_cmdshell', N'Ole Automation Procedures', N'Ad Hoc Distributed Queries', N'cross db ownership chaining', N'external scripts enabled', N'clr enabled', N'scan for startup procs')
                 AND c.value_in_use = 1 THEN N'Enabled; widens the attack surface unless the application needs it'
            ELSE N'' END AS Finding
INTO #Result
FROM sys.configurations AS c
WHERE c.name IN (N'xp_cmdshell', N'Ole Automation Procedures', N'clr enabled', N'clr strict security', N'Ad Hoc Distributed Queries', N'cross db ownership chaining',
                 N'remote access', N'remote admin connections', N'scan for startup procs', N'external scripts enabled', N'polybase network encryption',
                 N'c2 audit mode', N'common criteria compliance enabled', N'Database Mail XPs');

INSERT INTO #Result
SELECT N'Startup procedure', p.name, N'', N'Runs automatically every time SQL Server starts'
FROM master.sys.procedures AS p WHERE p.is_auto_executed = 1;

SELECT * FROM #Result;
