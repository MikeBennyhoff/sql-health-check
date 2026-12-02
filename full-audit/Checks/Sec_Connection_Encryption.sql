-- Security D: whether connections are encrypted, and the server's force-encryption and certificate settings.
-- Read-only.
-- SUMMARY-ROWS: 20
CREATE TABLE #Result (Kind varchar(30), Name nvarchar(200), Value nvarchar(400), ConnectionCount int NULL);

INSERT INTO #Result (Kind, Name, Value, ConnectionCount)
SELECT 'Connections', c.net_transport + N' / ' + c.auth_scheme, N'Encrypted = ' + CONVERT(nvarchar(10), c.encrypt_option), COUNT(*)
FROM sys.dm_exec_connections AS c
GROUP BY c.net_transport, c.auth_scheme, c.encrypt_option;

DECLARE @fe int, @cert nvarchar(400), @m nvarchar(2000);
BEGIN TRY
    EXEC master.dbo.xp_instance_regread N'HKEY_LOCAL_MACHINE', N'Software\Microsoft\Microsoft SQL Server\MSSQLServer\SuperSocketNetLib', N'ForceEncryption', @fe OUTPUT;
    EXEC master.dbo.xp_instance_regread N'HKEY_LOCAL_MACHINE', N'Software\Microsoft\Microsoft SQL Server\MSSQLServer\SuperSocketNetLib', N'Certificate', @cert OUTPUT;
    INSERT INTO #Result (Kind, Name, Value) VALUES ('Setting', N'Force Encryption', CASE WHEN @fe = 1 THEN N'Yes' WHEN @fe = 0 THEN N'No' ELSE N'Not set' END);
    INSERT INTO #Result (Kind, Name, Value) VALUES ('Setting', N'Certificate thumbprint', ISNULL(NULLIF(@cert, N''), N'None selected (SQL Server uses a self-generated certificate)'));
END TRY
BEGIN CATCH
    SET @m = N'Registry settings not read: ' + ERROR_MESSAGE();
    RAISERROR(N'%s', 10, 1, @m) WITH NOWAIT;
END CATCH

SELECT * FROM #Result;
