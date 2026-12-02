-- Indexes the optimizer wished it had, from the missing index DMVs (counts since the last restart), best first.
-- Review before creating: suggestions overlap each other and existing indexes, and key column order is not worked out for you.
-- Read-only.
-- SUMMARY-ROWS: 3
SELECT TOP (100)
       DB_NAME(d.database_id)                                   AS DatabaseName,
       d.statement                                              AS TableName,
       d.equality_columns                                       AS EqualityColumns,
       d.inequality_columns                                     AS InequalityColumns,
       d.included_columns                                       AS IncludedColumns,
       s.user_seeks + s.user_scans                              AS TimesWanted,
       CAST(s.avg_total_user_cost AS decimal(18, 2))            AS AvgQueryCost,
       CAST(s.avg_user_impact AS decimal(5, 1))                 AS EstimatedImprovementPct,
       CAST((s.user_seeks + s.user_scans) * s.avg_total_user_cost * s.avg_user_impact / 100.0 AS decimal(28, 1)) AS Score,
       COALESCE(s.last_user_seek, s.last_user_scan)             AS LastWanted,
       N'CREATE NONCLUSTERED INDEX ' + QUOTENAME(N'IX_missing_' + CAST(d.index_handle AS nvarchar(20)))
       + N' ON ' + d.statement
       + N' (' + ISNULL(d.equality_columns, N'')
       + CASE WHEN d.equality_columns IS NOT NULL AND d.inequality_columns IS NOT NULL THEN N', ' ELSE N'' END
       + ISNULL(d.inequality_columns, N'') + N')'
       + ISNULL(N' INCLUDE (' + d.included_columns + N')', N'') + N';' AS SuggestedStatement
FROM sys.dm_db_missing_index_details AS d
INNER JOIN sys.dm_db_missing_index_groups AS g ON g.index_handle = d.index_handle
INNER JOIN sys.dm_db_missing_index_group_stats AS s ON s.group_handle = g.index_group_handle
WHERE d.database_id > 4
  AND s.user_seeks + s.user_scans >= 10      -- leave out one-off requests
  AND s.avg_user_impact >= 20                -- and ones that would help little
ORDER BY Score DESC;
