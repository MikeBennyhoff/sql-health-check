-- OPT-IN: slow. sp_BlitzCache analysis of the 25 most CPU-hungry cached queries, with its warnings (implicit conversions, scalar functions,
-- cursors, key lookups, missing joins, ...). The query plan XML is left out of the result to keep the files small.
-- Runs where sp_BlitzCache is installed in master, or with -InstallKitToTempdb (created in tempdb for this check only, then dropped).
-- Off unless run with -IncludeOptIn Query_Cache_Check.
-- REQUIRES-PROC: sp_BlitzCache
-- RESULT-SET: first
-- DROP-COLUMNS: Query Plan
-- SUMMARY-ROWS: 20
EXEC dbo.sp_BlitzCache @SortOrder = 'cpu', @Top = 25;
