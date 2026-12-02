-- AG check 8: recent role changes and failover events.
-- Two sources: (1) the AlwaysOn_health extended-event files, (2) the SQL error log, which also records every replica role change.
-- If the AlwaysOn_health session is not running, no events are being recorded there: that is reported as a warning.
-- Needs sysadmin for the error log (xp_readerrorlog); without it only source 1 is used.
DECLARE @p nvarchar(4000) = CAST(SERVERPROPERTY('ErrorLogFileName') AS nvarchar(4000));
DECLARE @dir nvarchar(4000) = LEFT(@p, LEN(@p) - CHARINDEX(CASE WHEN @p LIKE N'%/%' THEN N'/' ELSE N'\' END, REVERSE(@p)) + 1);
DECLARE @pat nvarchar(4000) = @dir + N'AlwaysOn_health*.xel';
DECLARE @m nvarchar(2000);

IF EXISTS (SELECT 1 FROM sys.availability_groups)
   AND NOT EXISTS (SELECT 1 FROM sys.dm_xe_sessions WHERE name = N'AlwaysOn_health')
BEGIN
    SET @m = N'The AlwaysOn_health extended-event session is not running on this server, so failovers are not being recorded there. Start it: ALTER EVENT SESSION AlwaysOn_health ON SERVER STATE = START. The error log below still shows role changes.';
    RAISERROR(N'%s', 10, 1, @m) WITH NOWAIT;
END

CREATE TABLE #xe (EventName nvarchar(128), EventData xml);
CREATE TABLE #Result (
    EventTime datetime2 NULL, TimeKind nvarchar(10) NULL, Source nvarchar(10) NOT NULL, EventName nvarchar(128) NULL,
    AGName nvarchar(128) NULL, ReplicaName nvarchar(128) NULL, PreviousState nvarchar(60) NULL, CurrentState nvarchar(60) NULL,
    Message nvarchar(1000) NULL);

BEGIN TRY
    INSERT INTO #xe (EventName, EventData)
    SELECT object_name, CAST(event_data AS xml)
    FROM sys.fn_xe_file_target_read_file(@pat, NULL, NULL, NULL)
    WHERE object_name IN (N'availability_replica_state_change', N'availability_group_lease_expired',
                          N'availability_replica_automatic_failover_validation', N'availability_replica_manager_state_change');
END TRY
BEGIN CATCH
    SET @m = N'AlwaysOn_health files not read: ' + ERROR_MESSAGE();
    RAISERROR(N'%s', 10, 1, @m) WITH NOWAIT;
END CATCH

INSERT INTO #Result (EventTime, TimeKind, Source, EventName, AGName, ReplicaName, PreviousState, CurrentState)
SELECT TOP (300)
       EventData.value('(event/@timestamp)[1]', 'datetime2'), N'UTC', N'XE', EventName,
       EventData.value('(event/data[@name="availability_group_name"]/value)[1]', 'nvarchar(128)'),
       EventData.value('(event/data[@name="availability_replica_name"]/value)[1]', 'nvarchar(128)'),
       EventData.value('(event/data[@name="previous_state"]/text)[1]', 'nvarchar(60)'),
       EventData.value('(event/data[@name="current_state"]/text)[1]', 'nvarchar(60)')
FROM #xe
ORDER BY EventData.value('(event/@timestamp)[1]', 'datetime2') DESC;

-- error log: "The state of the local availability replica in availability group 'X' has changed from 'A' to 'B'."
CREATE TABLE #el (LogDate datetime, ProcessInfo nvarchar(100), [Text] nvarchar(max));
BEGIN TRY
    INSERT INTO #el EXEC master.dbo.xp_readerrorlog 0, 1, N'availability replica', N'has changed from', NULL, NULL, N'DESC';
END TRY
BEGIN CATCH
    SET @m = N'Error log not read: ' + ERROR_MESSAGE();
    RAISERROR(N'%s', 10, 1, @m) WITH NOWAIT;
END CATCH

INSERT INTO #Result (EventTime, TimeKind, Source, EventName, Message)
SELECT TOP (200) LogDate, N'local', N'ErrorLog', N'replica_state_change', LEFT([Text], 1000)
FROM #el
ORDER BY LogDate DESC;

SELECT * FROM #Result;
