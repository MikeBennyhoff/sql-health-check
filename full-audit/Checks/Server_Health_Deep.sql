-- OPT-IN: slow. sp_Blitz with its per-database object scan (@CheckUserDatabaseObjects = 1). Off unless run with -IncludeOptIn Server_Health_Deep.
-- Adds the findings that need a look inside every user database (indexes, triggers, foreign keys, ...). Can take many minutes on a large server.
-- REQUIRES-PROC: sp_Blitz
-- KIT-ALSO: sp_ineachdb
-- SKIP-IF-XPCMDSHELL-ON: sp_Blitz runs 'net start' and 'net localgroup administrators' through xp_cmdshell when it is enabled, so this check is skipped on such servers unless the runner is started with -AllowXpCmdshell.
-- Runs where sp_Blitz is already installed in master (or -DiagnosticDatabase), or, with -InstallKitToTempdb, from a copy created in tempdb for this check only and dropped afterwards.
-- Returns the findings directly (@OutputType TABLE) instead of writing dbo.BlitzResults,
-- so nothing is written. The runner keeps Priority 1-250.
EXEC dbo.sp_Blitz
     @CheckUserDatabaseObjects = 1,
     @CheckServerInfo          = 0,
     @OutputType               = 'TABLE';
