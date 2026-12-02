-- Rowstore indexes whose key columns repeat, or are the leading part of, another index's key columns on the same table.
-- Candidates for review, not an instruction to drop: check include columns, filters, uniqueness and usage first.
-- Own database loop over the user databases. Read-only.
-- SUMMARY-ROWS: 10
CREATE TABLE #Overlap (DatabaseName sysname, SchemaName sysname, TableName sysname, IndexName sysname,
                       KeyColumns nvarchar(max), IncludeColumns nvarchar(max), IsDisabled bit, OverlapsWith nvarchar(max));
DECLARE @db sysname, @sql nvarchar(max), @msg nvarchar(2048);
SET @sql = N'
SELECT i.object_id, i.index_id, i.name, i.is_disabled,
       (SELECT CAST(ic.column_id AS varchar(10)) + CASE WHEN ic.is_descending_key = 1 THEN ''D'' ELSE ''A'' END + '',''
        FROM sys.index_columns AS ic
        WHERE ic.object_id = i.object_id AND ic.index_id = i.index_id AND ic.key_ordinal > 0
        ORDER BY ic.key_ordinal FOR XML PATH('''')) AS KeySignature
INTO #Keys
FROM sys.indexes AS i
INNER JOIN sys.tables AS t ON t.object_id = i.object_id
WHERE i.type IN (1, 2) AND i.is_hypothetical = 0 AND t.is_ms_shipped = 0;

;WITH Pairs AS
(
    SELECT a.object_id, a.index_id, b.name AS OtherName
    FROM #Keys AS a
    INNER JOIN #Keys AS b ON b.object_id = a.object_id AND b.index_id <> a.index_id
    WHERE LEFT(b.KeySignature, LEN(a.KeySignature)) = a.KeySignature
       OR LEFT(a.KeySignature, LEN(b.KeySignature)) = b.KeySignature
)
INSERT #Overlap
SELECT DB_NAME(), OBJECT_SCHEMA_NAME(k.object_id), OBJECT_NAME(k.object_id), k.name,
       STUFF((SELECT N'', '' + c.name + CASE WHEN ic.is_descending_key = 1 THEN N'' DESC'' ELSE N'' ASC'' END
              FROM sys.index_columns AS ic
              INNER JOIN sys.columns AS c ON c.object_id = ic.object_id AND c.column_id = ic.column_id
              WHERE ic.object_id = k.object_id AND ic.index_id = k.index_id AND ic.key_ordinal > 0
              ORDER BY ic.key_ordinal FOR XML PATH(''''), TYPE).value(''.'', ''nvarchar(max)''), 1, 2, N''''),
       STUFF((SELECT N'', '' + c.name
              FROM sys.index_columns AS ic
              INNER JOIN sys.columns AS c ON c.object_id = ic.object_id AND c.column_id = ic.column_id
              WHERE ic.object_id = k.object_id AND ic.index_id = k.index_id AND ic.is_included_column = 1
              ORDER BY c.name FOR XML PATH(''''), TYPE).value(''.'', ''nvarchar(max)''), 1, 2, N''''),
       k.is_disabled,
       STUFF((SELECT N'', '' + p.OtherName FROM Pairs AS p
              WHERE p.object_id = k.object_id AND p.index_id = k.index_id
              ORDER BY p.OtherName FOR XML PATH(''''), TYPE).value(''.'', ''nvarchar(max)''), 1, 2, N'''')
FROM #Keys AS k
WHERE EXISTS (SELECT 1 FROM Pairs AS p WHERE p.object_id = k.object_id AND p.index_id = k.index_id);';

DECLARE dbs CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases WHERE database_id > 4 AND state_desc = N'ONLINE' AND source_database_id IS NULL;
OPEN dbs;
FETCH NEXT FROM dbs INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    BEGIN TRY
        DECLARE @run nvarchar(300) = QUOTENAME(@db) + N'.sys.sp_executesql';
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

SELECT DatabaseName, SchemaName, TableName, IndexName, KeyColumns, IncludeColumns, IsDisabled, OverlapsWith
FROM #Overlap
ORDER BY DatabaseName, SchemaName, TableName, KeyColumns, IndexName;
