-- AG drift 6 of 6: settings of the databases that are in an availability group (owner, compatibility level, isolation, options).
-- DRIFT-KEY: DatabaseName
-- DRIFT-COMPARE: OwnerName,CompatibilityLevel,RecoveryModel,CollationName,IsReadCommittedSnapshotOn,SnapshotIsolation,PageVerify,IsAutoCloseOn,IsAutoShrinkOn,IsTrustworthyOn,IsEncrypted,TargetRecoveryTimeSec
SELECT d.name AS DatabaseName,
       SUSER_SNAME(d.owner_sid) AS OwnerName,
       d.compatibility_level AS CompatibilityLevel,
       d.recovery_model_desc AS RecoveryModel,
       d.collation_name AS CollationName,
       d.is_read_committed_snapshot_on AS IsReadCommittedSnapshotOn,
       d.snapshot_isolation_state_desc AS SnapshotIsolation,
       d.page_verify_option_desc AS PageVerify,
       d.is_auto_close_on AS IsAutoCloseOn,
       d.is_auto_shrink_on AS IsAutoShrinkOn,
       d.is_trustworthy_on AS IsTrustworthyOn,
       d.is_encrypted AS IsEncrypted,
       d.target_recovery_time_in_seconds AS TargetRecoveryTimeSec,
       d.state_desc AS StateDesc
INTO #Result
FROM sys.databases AS d
WHERE d.replica_id IS NOT NULL;

SELECT * FROM #Result;
