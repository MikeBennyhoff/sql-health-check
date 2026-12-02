-- OPT-IN: slow. sp_BlitzIndex diagnosis of every database (duplicate, unused, missing, heavily written and badly designed indexes).
-- DEEPSCAN
-- EST-SECONDS: 300
-- LOAD: Heavy
-- Part of the -DeepScan group: also runs with -DeepScan, still only where sp_BlitzIndex is available (see below).
-- Runs where sp_BlitzIndex is installed in master, or with -InstallKitToTempdb (created in tempdb for this check only, then dropped).
-- Off unless run with -IncludeOptIn Index_Health_Check. Databases over 50 in number, or with over 100 partitions, are skipped by the procedure itself.
-- REQUIRES-PROC: sp_BlitzIndex
-- SUMMARY-ROWS: 20
EXEC dbo.sp_BlitzIndex @GetAllDatabases = 1, @Mode = 0;
