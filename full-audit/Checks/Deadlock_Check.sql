-- OPT-IN: sp_BlitzLock: every deadlock in the system_health record with the queries, tables and logins involved.
-- Runs where sp_BlitzLock is installed in master, or with -InstallKitToTempdb (created in tempdb for this check only, then dropped).
-- Off unless run with -IncludeOptIn Deadlock_Check (Start-Audit.cmd does).
-- REQUIRES-PROC: sp_BlitzLock
-- RESULT-SET: first
-- DROP-COLUMNS: deadlock_graph
-- SUMMARY-ROWS: 20
EXEC dbo.sp_BlitzLock;
