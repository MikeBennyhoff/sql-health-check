-- Pages SQL Server has flagged as damaged (msdb.suspect_pages) and pages repaired automatically in an availability group.
-- Read-only.
-- SUMMARY-ROWS: 20
CREATE TABLE #Result (Kind varchar(30), DatabaseName sysname NULL, FileId int NULL, PageId bigint NULL, EventType int NULL, LastUpdate datetime NULL, Detail nvarchar(400));

INSERT INTO #Result
SELECT 'Suspect page', DB_NAME(sp.database_id), sp.file_id, sp.page_id, sp.event_type, sp.last_update_date,
       CASE sp.event_type WHEN 1 THEN N'823 or 824 error' WHEN 2 THEN N'Bad checksum' WHEN 3 THEN N'Torn page' WHEN 4 THEN N'Restored' WHEN 5 THEN N'Repaired'
            WHEN 7 THEN N'Deallocated' ELSE N'' END
FROM msdb.dbo.suspect_pages AS sp;

IF EXISTS (SELECT 1 FROM sys.all_objects WHERE name = N'dm_hadr_auto_page_repair')
    EXEC (N'INSERT INTO #Result SELECT ''Auto page repair'', DB_NAME(database_id), file_id, page_id, NULL, modification_time,
            N''error type '' + CONVERT(nvarchar(10), error_type) + N'', status '' + CONVERT(nvarchar(10), page_status) FROM sys.dm_hadr_auto_page_repair');

SELECT * FROM #Result;
