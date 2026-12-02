-- Tables whose indexes carry a dependency that an ordinary "unused index" review does not see: change data capture (CDC) tracks the table through a
-- unique index (CdcSupportingIndex), change tracking and replication depend on the table's primary key, and a transactional or merge publication
-- (or a subscription that updates the table) fails if that key or the table's schema is touched. Dropping or disabling the wrong index here can stop
-- a capture job or a replication agent, not just slow a query. Check the flags before an index on a listed table is changed.
-- Read-only, metadata only; every database is listed in full (few tables carry these features).
-- SUMMARY-ROWS: 20
CREATE TABLE #R (
    DatabaseName sysname, SchemaName sysname, TableName sysname, ObjectId int, IsTrackedByCdc bit, CdcSupportingIndex sysname NULL,
    ChangeTracking bit, IsPublished bit, IsMergePublished bit, IsSyncTranSubscribed bit, IsReplicated bit, PrimaryKeyIndex sysname NULL);

DECLARE @db sysname, @sql nvarchar(max), @t nvarchar(max), @m nvarchar(2000);
DECLARE dbc CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases WHERE database_id > 4 AND state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1 ORDER BY name;
OPEN dbc;
FETCH NEXT FROM dbc INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @t = N'
INSERT INTO #R
SELECT DB_NAME(), sc.name, t.name, t.object_id, t.is_tracked_by_cdc, NULL, CASE WHEN ct.object_id IS NULL THEN 0 ELSE 1 END,
       t.is_published, t.is_merge_published, t.is_sync_tran_subscribed, t.is_replicated, pk.name
FROM sys.tables AS t
JOIN sys.schemas AS sc ON sc.schema_id = t.schema_id
LEFT JOIN sys.change_tracking_tables AS ct ON ct.object_id = t.object_id
LEFT JOIN sys.indexes AS pk ON pk.object_id = t.object_id AND pk.is_primary_key = 1
WHERE t.is_ms_shipped = 0
  AND (t.is_tracked_by_cdc = 1 OR t.is_published = 1 OR t.is_merge_published = 1 OR t.is_sync_tran_subscribed = 1 OR t.is_replicated = 1 OR ct.object_id IS NOT NULL);
IF EXISTS (SELECT 1 FROM #R WHERE DatabaseName = DB_NAME() AND IsTrackedByCdc = 1) AND OBJECT_ID(N~cdc.change_tables~) IS NOT NULL
    EXEC (N~UPDATE r SET CdcSupportingIndex = c.index_name FROM #R AS r JOIN cdc.change_tables AS c ON c.source_object_id = r.ObjectId WHERE r.DatabaseName = DB_NAME()~);';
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

SELECT
       DatabaseName, SchemaName, TableName, IsTrackedByCdc, CdcSupportingIndex, ChangeTracking, IsPublished, IsMergePublished, IsSyncTranSubscribed, IsReplicated, PrimaryKeyIndex
INTO #Result
FROM #R
ORDER BY DatabaseName, SchemaName, TableName;
SELECT * FROM #Result;
