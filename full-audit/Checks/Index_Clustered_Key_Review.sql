-- DEEPSCAN
-- EST-SECONDS: 30
-- LOAD: Medium
-- Part of the -DeepScan group.
-- The clustered key (or the lack of one) of each larger table. Every nonclustered index carries a copy of the clustered key in every row, so a poor
-- clustered key is paid for by every index on the table:
--   * Heap: no clustered index; rows can move and leave forwarding pointers (see Index_Physical_Stats), and a heap with many indexes is expensive;
--   * GUID key: random inserts split pages all over the index and the key is 16 bytes in every nonclustered row;
--   * Non-unique clustered key: SQL Server adds a hidden 4-byte value to every duplicate;
--   * Wide key (KeyBytes of 32 or more, with three or more nonclustered indexes): copied into every nonclustered index; variable-length columns are
--     counted at their declared maximum (max types as 8,000), so this is an upper bound, not the stored size;
--   * Nullable key column: allowed in a clustered key only through a primary key or a unique index that forbids it; shown for completeness.
-- Only tables with a finding are listed. A finding is a place to look, not a verdict: re-keying a clustered index is a big change and rebuilds every
-- index on the table. Metadata only. Tables of at least @MinRows rows (default 10,000); the @MaxPerDb with the most nonclustered indexes per database.
-- SUMMARY-ROWS: 20
DECLARE @MinRows bigint = 10000, @MaxPerDb int = 500;

CREATE TABLE #R (
    DatabaseName sysname, SchemaName sysname, TableName sysname, Table_Rows bigint, StorageType nvarchar(20), ClusteredIndex sysname NULL, IsUnique bit NULL,
    KeyColumns nvarchar(max) NULL, KeyColumnCount int, KeyBytes int, HasGuidKey bit, HasNullableKey bit, NonclusteredCount int, Finding nvarchar(200));

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000), @n int;
DECLARE dbc CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases WHERE database_id > 4 AND state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1 ORDER BY name;
OPEN dbc;
FETCH NEXT FROM dbc INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @t = N'
SELECT DB_NAME() AS d, sc.name AS s, o.name AS t, tr.r AS r, CASE WHEN i.index_id = 0 THEN N~Heap~ ELSE N~Clustered~ END AS st, i.name AS ci, i.is_unique AS iu,
       k.kl AS kl, COALESCE(k.kc, 0) AS kc, COALESCE(k.kb, 0) AS kb, COALESCE(k.guid, 0) AS g, COALESCE(k.nul, 0) AS nu,
       (SELECT COUNT(*) FROM sys.indexes AS n WHERE n.object_id = o.object_id AND n.index_id > 1 AND n.type = 2) AS nc
INTO #X
FROM sys.objects AS o
JOIN sys.schemas AS sc ON sc.schema_id = o.schema_id
JOIN sys.indexes AS i ON i.object_id = o.object_id AND i.index_id IN (0, 1) AND i.type IN (0, 1)      -- a heap or a rowstore clustered index (a clustered columnstore has no key)
CROSS APPLY (SELECT SUM(p.row_count) AS r FROM sys.dm_db_partition_stats AS p WHERE p.object_id = o.object_id AND p.index_id < 2) AS tr
OUTER APPLY (SELECT SUM(CASE WHEN c.max_length = -1 THEN 8000 ELSE c.max_length END) AS kb, COUNT(*) AS kc,
                    MAX(CASE WHEN ty.name = N~uniqueidentifier~ THEN 1 ELSE 0 END) AS guid, MAX(CONVERT(int, c.is_nullable)) AS nul,
                    STUFF((SELECT N~, ~ + c2.name + N~ (~ + ty2.name + N~)~ FROM sys.index_columns AS ic2
                           JOIN sys.columns AS c2 ON c2.object_id = ic2.object_id AND c2.column_id = ic2.column_id
                           JOIN sys.types AS ty2 ON ty2.user_type_id = c2.user_type_id
                           WHERE ic2.object_id = i.object_id AND ic2.index_id = i.index_id AND ic2.is_included_column = 0 AND ic2.key_ordinal > 0
                           ORDER BY ic2.key_ordinal FOR XML PATH(~~), TYPE).value(~.~, ~nvarchar(max)~), 1, 2, N~~) AS kl
             FROM sys.index_columns AS ic
             JOIN sys.columns AS c ON c.object_id = ic.object_id AND c.column_id = ic.column_id
             JOIN sys.types AS ty ON ty.user_type_id = c.user_type_id
             WHERE ic.object_id = i.object_id AND ic.index_id = i.index_id AND ic.is_included_column = 0 AND ic.key_ordinal > 0) AS k
WHERE o.type = ~U~ AND o.is_ms_shipped = 0 AND tr.r >= @MinRows;
SELECT TOP (@MaxPerDb) d, s, t, r, st, ci, iu, kl, kc, kb, g, nu, nc,
       CASE WHEN st = N~Heap~ THEN N~Heap (no clustered index)~
            WHEN g = 1 THEN N~GUID in the clustered key (random inserts, 16 bytes copied into every nonclustered index)~
            WHEN iu = 0 THEN N~Non-unique clustered key (a hidden 4-byte value is added to duplicates)~
            WHEN kb >= 32 AND nc >= 3 THEN N~Wide clustered key copied into every nonclustered index~
            END AS f
INTO #Y FROM #X
WHERE st = N~Heap~ OR g = 1 OR iu = 0 OR (kb >= 32 AND nc >= 3)
ORDER BY nc DESC, r DESC;
SELECT @n = @@ROWCOUNT;
INSERT INTO #R SELECT * FROM #Y;';
    SET @sql = N'USE ' + QUOTENAME(@db) + N'; ' + REPLACE(@t, N'~', N'''');
    BEGIN TRY
        SET @n = 0;
        EXEC sys.sp_executesql @sql, N'@MinRows bigint, @MaxPerDb int, @n int OUTPUT', @MinRows = @MinRows, @MaxPerDb = @MaxPerDb, @n = @n OUTPUT;
        IF @n >= @MaxPerDb
        BEGIN
            SET @m = N'Database ' + @db + N' has at least ' + CONVERT(nvarchar(20), @MaxPerDb) + N' tables with a clustered-key finding; only that many were listed.';
            RAISERROR(N'%s', 10, 1, @m) WITH NOWAIT;
        END
    END TRY
    BEGIN CATCH
        SET @m = N'Database ' + @db + N' skipped: ' + ERROR_MESSAGE();
        RAISERROR(N'%s', 10, 1, @m) WITH NOWAIT;
    END CATCH
    FETCH NEXT FROM dbc INTO @db;
END
CLOSE dbc;
DEALLOCATE dbc;

SELECT
       DatabaseName, SchemaName, TableName, Table_Rows, StorageType, ClusteredIndex, IsUnique, KeyColumns, KeyColumnCount, KeyBytes, HasGuidKey, HasNullableKey, NonclusteredCount, Finding
INTO #Result
FROM #R
ORDER BY NonclusteredCount DESC, Table_Rows DESC;
SELECT * FROM #Result;
