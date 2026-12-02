-- OPT-IN. sp_HealthParser (Darling Data, MIT license, see Kit\LICENSE_DarlingData.md): every deadlock recorded by the built-in system_health
-- session (default window: the last 7 days) with the queries, tables and logins involved. Reads what the server already recorded; nothing is created.
-- The deadlock graph XML is left out of the result to keep the files small. Returns no rows when there were no deadlocks.
-- Runs where sp_HealthParser is installed in master, or with -InstallKitToTempdb (created in tempdb for this check only, then dropped).
-- Off unless run with -IncludeOptIn DD_Health_Deadlocks.
-- REQUIRES-PROC: sp_HealthParser
-- RESULT-SET: with is_victim
-- DROP-COLUMNS: deadlock_graph
-- SUMMARY-ROWS: 20
EXEC dbo.sp_HealthParser @what_to_check = 'deadlock';
