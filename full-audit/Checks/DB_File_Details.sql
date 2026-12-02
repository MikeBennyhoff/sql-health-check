-- Size, used and free space of every database, split into data files and log files (MB).
-- Own database loop over the online databases; a database that cannot be read is reported as a warning. Read-only.
CREATE TABLE #Space (DatabaseName sysname, IsLog bit, SizeMB decimal(18, 2), UsedMB decimal(18, 2));
DECLARE @db sysname, @run nvarchar(300), @msg nvarchar(2048);
DECLARE @sql nvarchar(max) = N'
INSERT #Space (DatabaseName, IsLog, SizeMB, UsedMB)
SELECT DB_NAME(), CASE WHEN f.type = 1 THEN 1 ELSE 0 END, SUM(f.size / 128.0), SUM(ISNULL(FILEPROPERTY(f.name, ''SpaceUsed''), 0) / 128.0)
FROM sys.database_files AS f
WHERE f.type IN (0, 1)
GROUP BY CASE WHEN f.type = 1 THEN 1 ELSE 0 END;';

DECLARE dbs CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases WHERE state_desc = N'ONLINE' AND source_database_id IS NULL;
OPEN dbs;
FETCH NEXT FROM dbs INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    BEGIN TRY
        SET @run = QUOTENAME(@db) + N'.sys.sp_executesql';
        EXEC @run @sql;
    END TRY
    BEGIN CATCH
        SET @msg = N'Database skipped: ' + @db + N' (' + LEFT(ERROR_MESSAGE(), 1500) + N')';
        RAISERROR(N'%s', 10, 1, @msg) WITH NOWAIT;
    END CATCH;
    FETCH NEXT FROM dbs INTO @db;
END;
CLOSE dbs;
DEALLOCATE dbs;

WITH PerDatabase AS
(
    SELECT DatabaseName,
           SUM(CASE WHEN IsLog = 0 THEN SizeMB ELSE 0 END) AS DataSize,
           SUM(CASE WHEN IsLog = 0 THEN UsedMB ELSE 0 END) AS DataUsed,
           SUM(CASE WHEN IsLog = 1 THEN SizeMB ELSE 0 END) AS LogSize,
           SUM(CASE WHEN IsLog = 1 THEN UsedMB ELSE 0 END) AS LogUsed
    FROM #Space
    GROUP BY DatabaseName
)
SELECT DatabaseName                                                        AS [Database Name],
       CAST(ROUND(DataSize + LogSize, 0) AS int)                                     AS [DB Size (Mb)],
       CAST(ROUND(DataSize + LogSize - DataUsed - LogUsed, 0) AS int)                AS [DB Free (Mb)],
       CAST(ROUND(DataUsed + LogUsed, 0) AS int)                                     AS [DB Used (Mb)],
       CAST(ROUND(DataSize, 0) AS int)                                               AS [Data Size (Mb)],
       CAST(ROUND(DataSize - DataUsed, 0) AS int)                                    AS [Data Free (Mb)],
       CAST(ROUND(DataUsed, 0) AS int)                                               AS [Data Used (Mb)],
       CAST(100.0 * (DataSize - DataUsed) / NULLIF(DataSize, 0) AS decimal(5, 0)) AS [Data Free %],
       CAST(ROUND(LogSize, 0) AS int)                                                AS [Log Size (Mb)],
       CAST(ROUND(LogSize - LogUsed, 0) AS int)                                      AS [Log Free (Mb)],
       CAST(ROUND(LogUsed, 0) AS int)                                                AS [Log Used (Mb)],
       CAST(100.0 * (LogSize - LogUsed) / NULLIF(LogSize, 0) AS decimal(5, 0))    AS [Log Free %]
FROM PerDatabase
ORDER BY DatabaseName;
