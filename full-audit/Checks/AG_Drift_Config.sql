-- AG drift 1 of 6: sp_configure values. The runner compares these between replicas of the same AG.
-- DRIFT-KEY: SettingName
-- DRIFT-COMPARE: ValueInUse
SELECT c.name AS SettingName,
       CAST(c.value AS bigint) AS ConfiguredValue,
       CAST(c.value_in_use AS bigint) AS ValueInUse
INTO #Result
FROM sys.configurations AS c;

SELECT * FROM #Result;
