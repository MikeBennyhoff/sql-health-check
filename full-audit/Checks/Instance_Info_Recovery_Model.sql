-- Results go to a local #temp table.
CREATE TABLE #R (
    DatabaseName sysname, RecoveryModelDesc nvarchar(60), CompatibilityLevel int, FileType nvarchar(60),
    FileSizeMB money, MaxSze varchar(50), GrowthIncrement varchar(60));

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000);
DECLARE dbc CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases WHERE database_id > 4 AND state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1 ORDER BY name;
OPEN dbc;
FETCH NEXT FROM dbc INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @t = N'INSERT INTO #R
SELECT DB_NAME(), d.recovery_model_desc, d.compatibility_level, mf.type_desc,
       CAST(mf.size * 8.0 / 1024 AS MONEY),
       CASE WHEN mf.max_size = -1 THEN ~Unlimited~ ELSE CAST(mf.max_size * 8.0 / 1024 AS VARCHAR(50)) END,
       CASE WHEN mf.is_percent_growth = 1 THEN CAST(mf.growth AS VARCHAR(50)) + ~%~
            ELSE CAST(mf.growth * 8.0 / 1024 AS VARCHAR(50)) + ~ MB~ END
FROM sys.database_files mf
CROSS JOIN (SELECT recovery_model_desc, compatibility_level FROM sys.databases WHERE name = DB_NAME()) d;';
    SET @sql = N'USE ' + QUOTENAME(@db) + N'; ' + REPLACE(@t, N'~', N'''');
    BEGIN TRY
        EXEC sys.sp_executesql @sql;
    END TRY
    BEGIN CATCH
        SET @m = N'Database ' + @db + N' skipped: ' + ERROR_MESSAGE();
        RAISERROR(N'%s', 10, 1, @m) WITH NOWAIT;
    END CATCH
    FETCH NEXT FROM dbc INTO @db;
END
CLOSE dbc;
DEALLOCATE dbc;

SELECT @ServerLabel AS ServerLabel, @S AS ServerName, @DT AS CaptureDate,
       DatabaseName, RecoveryModelDesc, CompatibilityLevel, FileType, FileSizeMB, MaxSze, GrowthIncrement,
       'DefaultFilter' AS DatabaseFilterID
FROM #R
ORDER BY DatabaseName, FileType;
