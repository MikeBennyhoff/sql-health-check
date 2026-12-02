-- OPT-IN. sp_PressureDetector (Darling Data, MIT license, see Kit\LICENSE_DarlingData.md): worker-thread and scheduler pressure: threads in use and
-- available, queued and blocked requests, threads waiting for CPU, average runnable tasks. A snapshot of the moment the check ran, not a history.
-- Read-only. Runs where sp_PressureDetector is installed in master, or with -InstallKitToTempdb (created in tempdb for this check only, then dropped).
-- Off unless run with -IncludeOptIn DD_Pressure_Cpu.
-- REQUIRES-PROC: sp_PressureDetector
-- RESULT-SET: with total_threads
-- SUMMARY-ROWS: 20
EXEC dbo.sp_PressureDetector @what_to_check = 'cpu', @skip_queries = 1, @skip_plan_xml = 1, @skip_waits = 1, @skip_perfmon = 1;
