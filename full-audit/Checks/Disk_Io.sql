-- Disk I/O latency per database file since the last restart. Latency = stall time / number of I/Os, in ms.
-- Read-only.
-- SUMMARY-ROWS: 20
SELECT DB_NAME(vfs.database_id) AS DatabaseName, mf.name AS LogicalFileName, mf.type_desc AS FileType,
       CASE WHEN mf.physical_name LIKE N'http%' THEN N'Azure storage' ELSE LEFT(mf.physical_name, 2) END AS Drive,   -- Managed Instance files are blob URLs mf.physical_name AS PhysicalName,
       vfs.num_of_reads AS NumReads, vfs.num_of_writes AS NumWrites,
       vfs.io_stall_read_ms AS ReadStallMs, vfs.io_stall_write_ms AS WriteStallMs,
       CONVERT(decimal(12, 1), vfs.io_stall_read_ms * 1.0 / NULLIF(vfs.num_of_reads, 0)) AS ReadLatencyMs,
       CONVERT(decimal(12, 1), vfs.io_stall_write_ms * 1.0 / NULLIF(vfs.num_of_writes, 0)) AS WriteLatencyMs,
       CONVERT(decimal(12, 1), vfs.io_stall * 1.0 / NULLIF(vfs.num_of_reads + vfs.num_of_writes, 0)) AS LatencyMs,
       vfs.num_of_bytes_read / NULLIF(vfs.num_of_reads, 0) AS AvgBytesPerRead,
       vfs.num_of_bytes_written / NULLIF(vfs.num_of_writes, 0) AS AvgBytesPerWrite,
       (vfs.num_of_bytes_read + vfs.num_of_bytes_written) / NULLIF(vfs.num_of_reads + vfs.num_of_writes, 0) AS AvgBytesPerTransfer,
       vfs.size_on_disk_bytes / 1048576 AS SizeOnDiskMB
INTO #Result
FROM sys.dm_io_virtual_file_stats(NULL, NULL) AS vfs
JOIN sys.master_files AS mf ON mf.database_id = vfs.database_id AND mf.file_id = vfs.file_id;

SELECT * FROM #Result;
