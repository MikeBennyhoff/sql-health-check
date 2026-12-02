-- Replaces the bare Index_Duplicates list with a review: for every pair of rowstore indexes on one table where one index's key columns are the
-- start of the other's (or the keys are identical), which index is the DROP / MERGE CANDIDATE and which one to KEEP, with the evidence to decide:
--   * Relation: "Same key" or "Key is a prefix" (exact comparison on the ordered key list including ASC/DESC; no LIKE wildcards);
--   * FilterCompatible: the keep index is unfiltered, or has the same filter as the candidate (a filtered index cannot stand in for an unfiltered one);
--   * IncludesCovered: every key and include column of the candidate is also in the keep index; if not, ColumnsToAdd lists what must be added to the
--     keep index first (a MERGE), which is a separate action from a plain drop;
--   * usage (reads, writes), size, uniqueness, disabled state and foreign-key use of both indexes;
--   * Recommendation: a protected candidate (primary key, clustered, unique, unique constraint, referenced by a foreign key) is never "drop".
-- Same-key pairs appear once: the candidate is the unprotected one, then the one with fewer reads, then the later index.
-- Review before acting: usage counters restart with the instance (see UptimeDays); this check never changes anything. A "drop candidate" is a
-- candidate for review, not an instruction. If an application owns the schema, make a removal there too.
-- Load-controlled, metadata only (system views and the usage counters): the @MaxPerDb pairs with the most reads on the candidate are listed per database;
-- if a database has more, the check finishes as PARTIAL and says so. Heaps, columnstore, XML, spatial and memory-optimized indexes are out of scope here.
-- SUMMARY-ROWS: 20
DECLARE @MaxPerDb int = 500;

CREATE TABLE #IX (
    ObjectId int, IndexId int, SchemaName sysname, TableName sysname, IndexName sysname, IndexType tinyint,
    IsUnique bit, IsPK bit, IsUC bit, IsDisabled bit, FilterDef nvarchar(max) NULL, KeyCols nvarchar(max) NULL, IncCols nvarchar(max) NULL,
    IndexSize_MB decimal(18,2) NULL, Reads bigint, Writes bigint, IsFkParent bit);
CREATE TABLE #IC (ObjectId int, IndexId int, ColumnId int, ColName sysname);
CREATE TABLE #R (
    DatabaseName sysname, SchemaName sysname, TableName sysname, CandidateIndex sysname, KeepIndex sysname, Relation nvarchar(30),
    CandidateKeys nvarchar(max) NULL, KeepKeys nvarchar(max) NULL, CandidateIncludes nvarchar(max) NULL, KeepIncludes nvarchar(max) NULL,
    CandidateFilter nvarchar(max) NULL, KeepFilter nvarchar(max) NULL, FilterCompatible bit, IncludesCovered bit, ColumnsToAdd nvarchar(max) NULL,
    Cand_IndexType tinyint, Cand_IsUnique bit, Cand_IsPK bit, Cand_IsUC bit, Cand_IsDisabled bit, Cand_IsFkParent bit, Keep_IsUnique bit, Keep_IsDisabled bit,
    Cand_Size_MB decimal(18,2) NULL, Keep_Size_MB decimal(18,2) NULL, Cand_Reads bigint, Cand_Writes bigint, Keep_Reads bigint, Keep_Writes bigint);

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000), @n int;
DECLARE dbc CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases WHERE database_id > 4 AND state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1 ORDER BY name;
OPEN dbc;
FETCH NEXT FROM dbc INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @t = N'
TRUNCATE TABLE #IX; TRUNCATE TABLE #IC;
INSERT INTO #IX
SELECT i.object_id, i.index_id, sc.name, o.name, i.name, i.type, i.is_unique, i.is_primary_key, i.is_unique_constraint, i.is_disabled, i.filter_definition,
  STUFF((SELECT N~, ~ + c.name + CASE WHEN ic.is_descending_key = 1 THEN N~ DESC~ ELSE N~ ASC~ END
         FROM sys.index_columns AS ic JOIN sys.columns AS c ON c.object_id = ic.object_id AND c.column_id = ic.column_id
         WHERE ic.object_id = i.object_id AND ic.index_id = i.index_id AND ic.is_included_column = 0 AND ic.key_ordinal > 0
         ORDER BY ic.key_ordinal FOR XML PATH(~~), TYPE).value(~.~, ~nvarchar(max)~), 1, 2, N~~),
  STUFF((SELECT N~, ~ + c.name
         FROM sys.index_columns AS ic JOIN sys.columns AS c ON c.object_id = ic.object_id AND c.column_id = ic.column_id
         WHERE ic.object_id = i.object_id AND ic.index_id = i.index_id AND ic.is_included_column = 1
         ORDER BY ic.index_column_id FOR XML PATH(~~), TYPE).value(~.~, ~nvarchar(max)~), 1, 2, N~~),
  CONVERT(decimal(18,2), (SELECT SUM(p.used_page_count) FROM sys.dm_db_partition_stats AS p WHERE p.object_id = i.object_id AND p.index_id = i.index_id) * 8.0 / 1024.0),
  COALESCE(u.user_seeks + u.user_scans + u.user_lookups, 0), COALESCE(u.user_updates, 0),
  CASE WHEN EXISTS (SELECT 1 FROM sys.foreign_keys AS fk WHERE fk.referenced_object_id = i.object_id AND fk.key_index_id = i.index_id) THEN 1 ELSE 0 END
FROM sys.indexes AS i
JOIN sys.objects AS o ON o.object_id = i.object_id AND o.type = ~U~ AND o.is_ms_shipped = 0
JOIN sys.schemas AS sc ON sc.schema_id = o.schema_id
LEFT JOIN sys.dm_db_index_usage_stats AS u ON u.database_id = DB_ID() AND u.object_id = i.object_id AND u.index_id = i.index_id
WHERE i.index_id > 0 AND i.is_hypothetical = 0 AND i.type IN (1, 2) AND i.name IS NOT NULL;

INSERT INTO #IC
SELECT ic.object_id, ic.index_id, ic.column_id, c.name
FROM sys.index_columns AS ic JOIN sys.columns AS c ON c.object_id = ic.object_id AND c.column_id = ic.column_id
JOIN #IX AS x ON x.ObjectId = ic.object_id AND x.IndexId = ic.index_id;

INSERT INTO #R
SELECT TOP (@MaxPerDb) DB_NAME(), a.SchemaName, a.TableName, a.IndexName, b.IndexName,
  CASE WHEN a.KeyCols = b.KeyCols THEN N~Same key~ ELSE N~Key is a prefix~ END,
  a.KeyCols, b.KeyCols, a.IncCols, b.IncCols, a.FilterDef, b.FilterDef,
  CASE WHEN b.FilterDef IS NULL OR a.FilterDef = b.FilterDef THEN 1 ELSE 0 END,
  CASE WHEN NOT EXISTS (SELECT 1 FROM #IC AS ca WHERE ca.ObjectId = a.ObjectId AND ca.IndexId = a.IndexId
                        AND NOT EXISTS (SELECT 1 FROM #IC AS cb WHERE cb.ObjectId = b.ObjectId AND cb.IndexId = b.IndexId AND cb.ColumnId = ca.ColumnId))
       THEN 1 ELSE 0 END,
  STUFF((SELECT N~, ~ + ca.ColName FROM #IC AS ca WHERE ca.ObjectId = a.ObjectId AND ca.IndexId = a.IndexId
         AND NOT EXISTS (SELECT 1 FROM #IC AS cb WHERE cb.ObjectId = b.ObjectId AND cb.IndexId = b.IndexId AND cb.ColumnId = ca.ColumnId)
         ORDER BY ca.ColName FOR XML PATH(~~), TYPE).value(~.~, ~nvarchar(max)~), 1, 2, N~~),
  a.IndexType, a.IsUnique, a.IsPK, a.IsUC, a.IsDisabled, a.IsFkParent, b.IsUnique, b.IsDisabled,
  a.IndexSize_MB, b.IndexSize_MB, a.Reads, a.Writes, b.Reads, b.Writes
FROM #IX AS a
JOIN #IX AS b ON a.ObjectId = b.ObjectId AND a.IndexId <> b.IndexId
CROSS APPLY (SELECT CASE WHEN a.IsPK = 1 OR a.IsUnique = 1 OR a.IsUC = 1 OR a.IndexType = 1 THEN 1 ELSE 0 END AS p) AS pa
CROSS APPLY (SELECT CASE WHEN b.IsPK = 1 OR b.IsUnique = 1 OR b.IsUC = 1 OR b.IndexType = 1 THEN 1 ELSE 0 END AS p) AS pb
WHERE a.KeyCols IS NOT NULL AND b.KeyCols IS NOT NULL
  AND ( (a.KeyCols <> b.KeyCols AND CHARINDEX(a.KeyCols + N~, ~, b.KeyCols) = 1)
     OR (a.KeyCols = b.KeyCols AND (pa.p < pb.p OR (pa.p = pb.p AND (a.Reads < b.Reads OR (a.Reads = b.Reads AND a.IndexId > b.IndexId))))) )
ORDER BY a.Reads DESC, a.TableName, a.IndexName;
SELECT @n = @@ROWCOUNT;';
    SET @sql = N'USE ' + QUOTENAME(@db) + N'; ' + REPLACE(@t, N'~', N'''');
    BEGIN TRY
        SET @n = 0;
        EXEC sys.sp_executesql @sql, N'@MaxPerDb int, @n int OUTPUT', @MaxPerDb = @MaxPerDb, @n = @n OUTPUT;
        IF @n >= @MaxPerDb
        BEGIN
            SET @m = N'Database ' + @db + N' has at least ' + CONVERT(nvarchar(20), @MaxPerDb) + N' overlapping pairs; only that many were listed.';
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
       DATEDIFF(DAY, (SELECT sqlserver_start_time FROM sys.dm_os_sys_info), GETDATE()) AS UptimeDays,
       DatabaseName, SchemaName, TableName, CandidateIndex, KeepIndex, Relation,
       CASE WHEN Keep_IsDisabled = 1 THEN N'Review: the keep index is disabled'
            WHEN Cand_IsPK = 1 THEN N'Protected: primary key'
            WHEN Cand_IndexType = 1 THEN N'Protected: clustered index'
            WHEN Cand_IsUnique = 1 OR Cand_IsUC = 1 THEN N'Protected: enforces uniqueness'
            WHEN Cand_IsFkParent = 1 THEN N'Protected: referenced by a foreign key'
            WHEN FilterCompatible = 0 THEN N'Review: the filters differ'
            WHEN IncludesCovered = 1 THEN N'Drop candidate: fully covered by the keep index'
            ELSE N'Merge candidate: add ' + COALESCE(ColumnsToAdd, N'?') + N' to the keep index, then drop this one' END AS Recommendation,
       FilterCompatible, IncludesCovered, ColumnsToAdd,
       CandidateKeys, KeepKeys, CandidateIncludes, KeepIncludes, CandidateFilter, KeepFilter,
       Cand_IsUnique, Cand_IsPK, Cand_IsUC, Cand_IsDisabled, Cand_IsFkParent, Keep_IsUnique, Keep_IsDisabled,
       Cand_Size_MB, Keep_Size_MB, Cand_Reads, Cand_Writes, Keep_Reads, Keep_Writes
INTO #Result
FROM #R
ORDER BY DatabaseName, SchemaName, TableName, CandidateIndex;
SELECT * FROM #Result;
