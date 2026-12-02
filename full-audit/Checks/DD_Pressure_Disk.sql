-- OPT-IN. sp_PressureDetector (Darling Data, MIT license, see Kit\LICENSE_DarlingData.md): per-database-file read and write latency since the
-- instance started (average stall in ms, volume read and written). Fills the "disk I/O per file" gap. Files under 20 ms average are not listed
-- unless the server is slow; that is the threshold this check passes. Point-in-time total since restart, not a trend.
-- Read-only. Runs where sp_PressureDetector is installed in master, or with -InstallKitToTempdb (created in tempdb for this check only, then dropped).
-- Off unless run with -IncludeOptIn DD_Pressure_Disk.
-- REQUIRES-PROC: sp_PressureDetector
-- RESULT-SET: with avg_read_stall_ms
-- SUMMARY-ROWS: 20
EXEC dbo.sp_PressureDetector @what_to_check = 'all', @skip_queries = 1, @skip_plan_xml = 1, @skip_waits = 1, @skip_perfmon = 1, @minimum_disk_latency_ms = 20;
