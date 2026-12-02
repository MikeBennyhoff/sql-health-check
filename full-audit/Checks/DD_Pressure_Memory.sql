-- OPT-IN. sp_PressureDetector (Darling Data, MIT license, see Kit\LICENSE_DarlingData.md): memory-grant pressure per resource semaphore: target and
-- available memory, memory granted and used by running queries, queries waiting for a grant, grant timeouts and forced grants.
-- A snapshot of the moment the check ran, not a history. Read-only.
-- Runs where sp_PressureDetector is installed in master, or with -InstallKitToTempdb (created in tempdb for this check only, then dropped).
-- Off unless run with -IncludeOptIn DD_Pressure_Memory.
-- REQUIRES-PROC: sp_PressureDetector
-- RESULT-SET: with resource_semaphore_id
-- SUMMARY-ROWS: 20
EXEC dbo.sp_PressureDetector @what_to_check = 'memory', @skip_queries = 1, @skip_plan_xml = 1, @skip_waits = 1, @skip_perfmon = 1;
