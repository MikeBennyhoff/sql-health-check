-- Loops every online user database and adds DatabaseName.
-- Review before acting: an index with zero reads since the last restart may still be needed (month-end, etc.).
-- Nonclustered only, and never a primary key, unique constraint or unique index (dropping one loses what it enforces);
-- the DROP command now names the schema; TableSize_MB is the whole table (all its indexes), IndexSize_MB is this index (pages in use).
-- Still true: only indexes that have a usage-stats row appear, so an index with no reads AND no writes since restart is not listed here.
CREATE TABLE #D (
    DatabaseName sysname, TableName sysname NULL, IndexName sysname NULL, IndexType nvarchar(60), user_seeks bigint, user_scans bigint,
    user_lookups bigint, user_updates bigint, user_reads bigint, user_writes bigint, TableSize_MB decimal(18,2), IndexSize_MB decimal(18,2),
    DropIndexCommand nvarchar(600) NULL, IsPrimaryKey varchar(3));

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000);
DECLARE dbc CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases WHERE database_id > 4 AND state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1 ORDER BY name;
OPEN dbc;
FETCH NEXT FROM dbc INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @t = N'INSERT INTO #D
SELECT DB_NAME(), OBJECT_NAME(s.[object_id]), i.name, i.type_desc, s.user_seeks, s.user_scans, s.user_lookups, s.user_updates,
       (s.user_seeks + s.user_scans + s.user_lookups), s.user_updates,
       ROUND((SELECT SUM(t.[reserved_page_count]) FROM sys.dm_db_partition_stats AS t WHERE t.[object_id] = s.[object_id]) * 8 / 1024.0, 2),
       ROUND(SUM(p.[used_page_count]) * 8 / 1024.0, 2),
       ~DROP INDEX ~ + QUOTENAME(i.name) + ~ ON ~ + QUOTENAME(OBJECT_SCHEMA_NAME(s.[object_id])) + ~.~ + QUOTENAME(OBJECT_NAME(s.[object_id])),
       CASE WHEN kc.type_desc = ~PRIMARY_KEY_CONSTRAINT~ THEN ~Yes~ ELSE ~No~ END
FROM sys.dm_db_index_usage_stats AS s
JOIN sys.indexes AS i ON s.[object_id] = i.[object_id] AND s.index_id = i.index_id
JOIN sys.dm_db_partition_stats AS p ON s.[object_id] = p.[object_id] AND s.index_id = p.[index_id]
LEFT JOIN sys.key_constraints AS kc ON kc.parent_object_id = s.[object_id] AND kc.unique_index_id = i.index_id AND kc.type = ~PK~
WHERE OBJECTPROPERTY(s.[object_id], ~IsUserTable~) = 1
  AND s.database_id = DB_ID()
  AND i.type_desc = ~NONCLUSTERED~
  AND i.is_primary_key = 0 AND i.is_unique_constraint = 0 AND i.is_unique = 0
  AND (s.user_seeks + s.user_scans + s.user_lookups) = 0
GROUP BY s.[object_id], i.name, i.type_desc, s.user_seeks, s.user_scans, s.user_lookups, s.user_updates, kc.type_desc;';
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

SELECT @C AS ServerLabel, @@SERVERNAME AS ServerName, GETDATE() AS CaptureDate, *
FROM #D
ORDER BY user_updates DESC;
