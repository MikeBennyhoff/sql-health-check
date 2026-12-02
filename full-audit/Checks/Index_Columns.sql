-- Key and include columns of each index WITH data type and width, plus filter, fill factor
-- and compression. Lets a missing-index suggestion be matched to an existing index ("widen this one") and flags keys that are
-- too wide (nonclustered key limit 1,700 bytes, clustered 900) or LOB columns. Joins to Index_Inventory on Database/Schema/Table/Index.
-- Load-controlled, metadata only: same set as Index_Inventory (indexes of @MinMB or more, or 1,000+ writes), @MaxPerDb largest per database.
DECLARE @MinMB decimal(18,2) = 10, @MaxPerDb int = 300;

CREATE TABLE #R (
    DatabaseName sysname, SchemaName sysname, TableName sysname, IndexName sysname, IndexType tinyint,
    KeyColumns nvarchar(max) NULL, IncludeColumns nvarchar(max) NULL, KeyBytes int NULL, HasLobKeyColumn bit NULL,
    FilterDefinition nvarchar(max) NULL, Fill_Factor tinyint, Compression nvarchar(60) NULL, IndexSize_MB decimal(18,2));

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000);
DECLARE dbc CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases WHERE database_id > 4 AND state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1 ORDER BY name;
OPEN dbc;
FETCH NEXT FROM dbc INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @t = N'
INSERT INTO #R
SELECT TOP (@MaxPerDb) DB_NAME(), sc.name, o.name, i.name, i.type,
  STUFF((SELECT N'', '' + c.name + N'' ('' + ty.name
           + CASE WHEN ty.name IN (~varchar~,~nvarchar~,~char~,~nchar~,~varbinary~,~binary~)
                  THEN N''('' + CASE WHEN c.max_length = -1 THEN N''max'' WHEN ty.name IN (~nvarchar~,~nchar~) THEN CONVERT(nvarchar(10), c.max_length / 2) ELSE CONVERT(nvarchar(10), c.max_length) END + N'')''
                  WHEN ty.name IN (~decimal~,~numeric~) THEN N''('' + CONVERT(nvarchar(10), c.precision) + N'','' + CONVERT(nvarchar(10), c.scale) + N'')'' ELSE N'''' END
           + N'')'' + CASE WHEN ic.is_descending_key = 1 THEN N'' DESC'' ELSE N'''' END
         FROM sys.index_columns AS ic JOIN sys.columns AS c ON c.object_id = ic.object_id AND c.column_id = ic.column_id
         JOIN sys.types AS ty ON ty.user_type_id = c.user_type_id
         WHERE ic.object_id = i.object_id AND ic.index_id = i.index_id AND ic.is_included_column = 0 ORDER BY ic.key_ordinal
         FOR XML PATH(~~), TYPE).value(~.~, ~nvarchar(max)~), 1, 2, N~~),
  STUFF((SELECT N'', '' + c.name + N'' ('' + ty.name + N'')''
         FROM sys.index_columns AS ic JOIN sys.columns AS c ON c.object_id = ic.object_id AND c.column_id = ic.column_id
         JOIN sys.types AS ty ON ty.user_type_id = c.user_type_id
         WHERE ic.object_id = i.object_id AND ic.index_id = i.index_id AND ic.is_included_column = 1 ORDER BY ic.index_column_id
         FOR XML PATH(~~), TYPE).value(~.~, ~nvarchar(max)~), 1, 2, N~~),
  (SELECT SUM(CASE WHEN c.max_length = -1 THEN 0 ELSE c.max_length END) FROM sys.index_columns AS ic
     JOIN sys.columns AS c ON c.object_id = ic.object_id AND c.column_id = ic.column_id
     WHERE ic.object_id = i.object_id AND ic.index_id = i.index_id AND ic.is_included_column = 0),
  CASE WHEN EXISTS (SELECT 1 FROM sys.index_columns AS ic JOIN sys.columns AS c ON c.object_id = ic.object_id AND c.column_id = ic.column_id
                    WHERE ic.object_id = i.object_id AND ic.index_id = i.index_id AND ic.is_included_column = 0 AND c.max_length = -1) THEN 1 ELSE 0 END,
  i.filter_definition, i.fill_factor,
  (SELECT MAX(p2.data_compression_desc) FROM sys.partitions AS p2 WHERE p2.object_id = i.object_id AND p2.index_id = i.index_id),
  CONVERT(decimal(18,2), p.used_pages * 8.0 / 1024.0)
FROM sys.indexes AS i
JOIN sys.objects AS o ON o.object_id = i.object_id AND o.type = ~U~ AND o.is_ms_shipped = 0
JOIN sys.schemas AS sc ON sc.schema_id = o.schema_id
JOIN (SELECT object_id, index_id, SUM(used_page_count) AS used_pages FROM sys.dm_db_partition_stats GROUP BY object_id, index_id) AS p
     ON p.object_id = i.object_id AND p.index_id = i.index_id
LEFT JOIN sys.dm_db_index_usage_stats AS u ON u.database_id = DB_ID() AND u.object_id = i.object_id AND u.index_id = i.index_id
WHERE i.index_id > 0 AND i.is_hypothetical = 0 AND i.name IS NOT NULL
  AND (p.used_pages * 8.0 / 1024.0 >= @MinMB OR COALESCE(u.user_updates, 0) >= 1000)
ORDER BY p.used_pages DESC;';
    SET @sql = N'USE ' + QUOTENAME(@db) + N'; ' + REPLACE(@t, N'~', N'''');
    BEGIN TRY
        EXEC sys.sp_executesql @sql, N'@MinMB decimal(18,2), @MaxPerDb int', @MinMB = @MinMB, @MaxPerDb = @MaxPerDb;
    END TRY
    BEGIN CATCH
        SET @m = N'Database ' + @db + N' skipped: ' + ERROR_MESSAGE();
        RAISERROR(N'%s', 10, 1, @m) WITH NOWAIT;
    END CATCH
    FETCH NEXT FROM dbc INTO @db;
END
CLOSE dbc;
DEALLOCATE dbc;

SELECT @C AS ServerLabel, @@SERVERNAME AS ServerName, GETDATE() AS CaptureDate,
       DatabaseName, SchemaName, TableName, IndexName, IndexType, KeyColumns, IncludeColumns, KeyBytes, HasLobKeyColumn,
       FilterDefinition, Fill_Factor, Compression, IndexSize_MB
FROM #R
ORDER BY IndexSize_MB DESC;
