-- Database design smells that cost performance or space, per user database: clustered keys on a GUID, wide clustered keys, tables with many
-- indexes, and columns of the old text, ntext and image types. At most 50 rows per kind per database. Read-only.
-- SUMMARY-ROWS: 30
CREATE TABLE #Result (Smell varchar(40), DatabaseName sysname, ObjectName nvarchar(300), Detail nvarchar(300));

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000);
SET @t = N'
INSERT INTO #Result
SELECT TOP (50) ~Clustered key is a GUID~, DB_NAME(), QUOTENAME(s.name) + ~.~ + QUOTENAME(o.name), ~Random GUID keys split pages and fragment the table; rows: ~ + CONVERT(nvarchar(30), p.rws)
FROM sys.indexes i JOIN sys.objects o ON o.object_id = i.object_id AND o.type = ~U~ AND o.is_ms_shipped = 0
JOIN sys.schemas s ON s.schema_id = o.schema_id
JOIN sys.index_columns ic ON ic.object_id = i.object_id AND ic.index_id = i.index_id AND ic.key_ordinal = 1
JOIN sys.columns c ON c.object_id = ic.object_id AND c.column_id = ic.column_id AND c.system_type_id = 36
CROSS APPLY (SELECT SUM(rows) AS rws FROM sys.partitions WHERE object_id = i.object_id AND index_id = 1) p
WHERE i.type = 1 AND p.rws > 10000
  AND NOT EXISTS (SELECT 1 FROM sys.default_constraints dc WHERE dc.parent_object_id = c.object_id AND dc.parent_column_id = c.column_id AND dc.definition LIKE ~%sequentialid%~)
ORDER BY p.rws DESC;
INSERT INTO #Result
SELECT TOP (50) ~Wide clustered key~, DB_NAME(), QUOTENAME(s.name) + ~.~ + QUOTENAME(o.name), ~Clustered key is ~ + CONVERT(nvarchar(10), k.w) + ~ bytes; every other index repeats it~
FROM sys.indexes i JOIN sys.objects o ON o.object_id = i.object_id AND o.type = ~U~ AND o.is_ms_shipped = 0
JOIN sys.schemas s ON s.schema_id = o.schema_id
CROSS APPLY (SELECT SUM(CASE WHEN c.max_length < 0 THEN 8000 ELSE c.max_length END) AS w FROM sys.index_columns ic JOIN sys.columns c ON c.object_id = ic.object_id AND c.column_id = ic.column_id WHERE ic.object_id = i.object_id AND ic.index_id = i.index_id AND ic.is_included_column = 0) k
WHERE i.type = 1 AND k.w > 64 ORDER BY k.w DESC;
INSERT INTO #Result
SELECT TOP (50) ~Many indexes on one table~, DB_NAME(), QUOTENAME(s.name) + ~.~ + QUOTENAME(o.name), CONVERT(nvarchar(10), COUNT(*)) + ~ nonclustered indexes; every write has to update each one~
FROM sys.indexes i JOIN sys.objects o ON o.object_id = i.object_id AND o.type = ~U~ AND o.is_ms_shipped = 0
JOIN sys.schemas s ON s.schema_id = o.schema_id
WHERE i.type = 2 GROUP BY s.name, o.name HAVING COUNT(*) > 12 ORDER BY COUNT(*) DESC;
INSERT INTO #Result
SELECT TOP (50) ~Old text, ntext or image column~, DB_NAME(), QUOTENAME(s.name) + ~.~ + QUOTENAME(o.name) + ~.~ + QUOTENAME(c.name), ~Type ~ + t.name + ~ was deprecated long ago; use varchar(max), nvarchar(max) or varbinary(max)~
FROM sys.columns c JOIN sys.objects o ON o.object_id = c.object_id AND o.type = ~U~ AND o.is_ms_shipped = 0
JOIN sys.schemas s ON s.schema_id = o.schema_id JOIN sys.types t ON t.user_type_id = c.user_type_id
WHERE c.system_type_id IN (34, 35, 99) ORDER BY o.name;';
DECLARE dbc CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases WHERE state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1 AND database_id > 4 AND source_database_id IS NULL ORDER BY name;
OPEN dbc;
FETCH NEXT FROM dbc INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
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

SELECT * FROM #Result ORDER BY Smell, DatabaseName, ObjectName;
