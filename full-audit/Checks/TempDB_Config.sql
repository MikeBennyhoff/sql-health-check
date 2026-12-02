-- tempdb configuration: data file count against logical processors, file sizes, growth.
-- Read-only.
-- SUMMARY-ROWS: 20
DECLARE @cpu int = (SELECT cpu_count FROM sys.dm_os_sys_info);
DECLARE @dataFiles int = (SELECT COUNT(*) FROM tempdb.sys.database_files WHERE type = 0);
DECLARE @distinctSizes int = (SELECT COUNT(DISTINCT size) FROM tempdb.sys.database_files WHERE type = 0);
DECLARE @distinctGrowth int = (SELECT COUNT(DISTINCT CONVERT(varchar(20), growth) + '/' + CONVERT(varchar(2), is_percent_growth)) FROM tempdb.sys.database_files WHERE type = 0);
DECLARE @ideal int = CASE WHEN @cpu > 8 THEN 8 ELSE @cpu END;

SELECT f.name AS LogicalFileName, f.type_desc AS FileType, f.physical_name AS PhysicalName, f.size / 128 AS SizeMB,
       CASE WHEN f.is_percent_growth = 1 THEN CONVERT(varchar(20), f.growth) + ' %' ELSE CONVERT(varchar(20), f.growth / 128) + ' MB' END AS Growth,
       CASE f.max_size WHEN -1 THEN NULL WHEN 268435456 THEN NULL ELSE f.max_size / 128 END AS MaxSizeMB,
       @dataFiles AS DataFileCount, @cpu AS LogicalProcessors,
       CASE WHEN f.type = 0 AND @dataFiles < @ideal THEN N'Fewer data files (' + CONVERT(nvarchar(10), @dataFiles) + N') than the usual guidance (' + CONVERT(nvarchar(10), @ideal) + N')'
            WHEN f.type = 0 AND @distinctSizes > 1 THEN N'Data files are not all the same size'
            WHEN f.type = 0 AND @distinctGrowth > 1 THEN N'Data files do not all grow by the same amount'
            WHEN f.is_percent_growth = 1 THEN N'Grows by percent'
            WHEN LEFT(f.physical_name, 3) = N'C:\' THEN N'On the C: drive'
            ELSE N'' END AS Finding
INTO #Result
FROM tempdb.sys.database_files AS f;

SELECT * FROM #Result;
