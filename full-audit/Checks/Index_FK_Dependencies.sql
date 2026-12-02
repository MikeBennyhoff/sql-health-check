-- Foreign keys with: (a) whether the child table has an index that starts with the FK columns
-- (without one, deleting or updating a parent row scans the child table), and (b) which unique index on the parent the FK references
-- (an index that looks unused may be what the constraint depends on, so it must not be dropped without handling the FK).
-- Load-controlled, metadata only: foreign keys whose child table has at least @MinRows rows; the @MaxPerDb most important per database
-- (unsupported FKs first, then largest child table).
DECLARE @MinRows bigint = 1000, @MaxPerDb int = 500;

CREATE TABLE #R (
    DatabaseName sysname, FKName sysname, ChildSchema sysname, ChildTable sysname, ChildColumns nvarchar(max) NULL,
    ParentSchema sysname, ParentTable sysname, ParentColumns nvarchar(max) NULL, ParentIndexName sysname NULL,
    ChildRows bigint, ChildSupportingIndex sysname NULL, ChildHasSupportingIndex bit, IsDisabled bit, IsNotTrusted bit);

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000);
DECLARE dbc CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases WHERE database_id > 4 AND state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1 ORDER BY name;
OPEN dbc;
FETCH NEXT FROM dbc INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @t = N'
INSERT INTO #R
SELECT TOP (@MaxPerDb) DB_NAME(), fk.name, cs.name, co.name,
  STUFF((SELECT N'', '' + c.name FROM sys.foreign_key_columns AS f JOIN sys.columns AS c ON c.object_id = f.parent_object_id AND c.column_id = f.parent_column_id
         WHERE f.constraint_object_id = fk.object_id ORDER BY f.constraint_column_id FOR XML PATH(~~), TYPE).value(~.~, ~nvarchar(max)~), 1, 2, N~~),
  ps.name, po.name,
  STUFF((SELECT N'', '' + c.name FROM sys.foreign_key_columns AS f JOIN sys.columns AS c ON c.object_id = f.referenced_object_id AND c.column_id = f.referenced_column_id
         WHERE f.constraint_object_id = fk.object_id ORDER BY f.constraint_column_id FOR XML PATH(~~), TYPE).value(~.~, ~nvarchar(max)~), 1, 2, N~~),
  pi.name, rc.rows, sup.name, CASE WHEN sup.name IS NULL THEN 0 ELSE 1 END, fk.is_disabled, fk.is_not_trusted
FROM sys.foreign_keys AS fk
JOIN sys.objects AS co ON co.object_id = fk.parent_object_id
JOIN sys.schemas AS cs ON cs.schema_id = co.schema_id
JOIN sys.objects AS po ON po.object_id = fk.referenced_object_id
JOIN sys.schemas AS ps ON ps.schema_id = po.schema_id
LEFT JOIN sys.indexes AS pi ON pi.object_id = fk.referenced_object_id AND pi.index_id = fk.key_index_id
CROSS APPLY (SELECT COALESCE(SUM(p.row_count), 0) AS rows FROM sys.dm_db_partition_stats AS p WHERE p.object_id = fk.parent_object_id AND p.index_id < 2) AS rc
OUTER APPLY (SELECT TOP (1) i.name FROM sys.indexes AS i
             WHERE i.object_id = fk.parent_object_id AND i.index_id > 0 AND i.is_hypothetical = 0 AND i.is_disabled = 0
               AND (SELECT COUNT(*) FROM sys.foreign_key_columns AS f JOIN sys.index_columns AS ic
                         ON ic.object_id = i.object_id AND ic.index_id = i.index_id AND ic.column_id = f.parent_column_id AND ic.is_included_column = 0
                        AND ic.key_ordinal BETWEEN 1 AND (SELECT COUNT(*) FROM sys.foreign_key_columns AS f2 WHERE f2.constraint_object_id = fk.object_id)
                    WHERE f.constraint_object_id = fk.object_id)
                   = (SELECT COUNT(*) FROM sys.foreign_key_columns AS f3 WHERE f3.constraint_object_id = fk.object_id)
             ORDER BY i.index_id) AS sup
WHERE co.is_ms_shipped = 0 AND rc.rows >= @MinRows
ORDER BY CASE WHEN sup.name IS NULL THEN 0 ELSE 1 END, rc.rows DESC;';
    SET @sql = N'USE ' + QUOTENAME(@db) + N'; ' + REPLACE(@t, N'~', N'''');
    BEGIN TRY
        EXEC sys.sp_executesql @sql, N'@MinRows bigint, @MaxPerDb int', @MinRows = @MinRows, @MaxPerDb = @MaxPerDb;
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
       DatabaseName, FKName, ChildSchema, ChildTable, ChildColumns, ParentSchema, ParentTable, ParentColumns, ParentIndexName,
       ChildRows, ChildSupportingIndex, ChildHasSupportingIndex, IsDisabled, IsNotTrusted
FROM #R
ORDER BY ChildHasSupportingIndex, ChildRows DESC;
