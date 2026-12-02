-- Latest full, differential and log backup per database: where it was written, on the same drive as the data, checksum, compression.
-- Read-only.
-- SUMMARY-ROWS: 20
WITH B AS (
    SELECT bs.database_name, bs.type, bs.backup_finish_date, bs.has_backup_checksums, bmf.physical_device_name,
           CASE WHEN bs.compressed_backup_size < bs.backup_size THEN 1 ELSE 0 END AS compressed,
           ROW_NUMBER() OVER (PARTITION BY bs.database_name, bs.type ORDER BY bs.backup_finish_date DESC) AS rn
    FROM msdb.dbo.backupset AS bs
    JOIN msdb.dbo.backupmediafamily AS bmf ON bmf.media_set_id = bs.media_set_id
    WHERE bs.type IN ('D', 'I', 'L') AND bs.backup_finish_date >= DATEADD(DAY, -30, GETDATE()))
SELECT B.database_name AS DatabaseName, CASE B.type WHEN 'D' THEN 'Full' WHEN 'I' THEN 'Differential' ELSE 'Log' END AS BackupType,
       B.backup_finish_date AS LastBackup, B.physical_device_name AS Destination,
       CASE WHEN B.physical_device_name LIKE '[A-Za-z]:\%' THEN LEFT(B.physical_device_name, 3) ELSE NULL END AS DestinationDrive,
       CASE WHEN B.physical_device_name LIKE '[A-Za-z]:\%' AND EXISTS (
            SELECT 1 FROM sys.master_files AS mf JOIN sys.databases AS d ON d.database_id = mf.database_id
            WHERE d.name = B.database_name AND LEFT(mf.physical_name, 3) = LEFT(B.physical_device_name, 3)) THEN 1 ELSE 0 END AS SameDriveAsData,
       B.has_backup_checksums AS HasChecksum, B.compressed AS IsCompressed
INTO #Result
FROM B WHERE B.rn = 1;

SELECT * FROM #Result;
