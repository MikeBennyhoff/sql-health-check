-- AG check 9: database-mirroring (AG) endpoint: state, port, encryption and certificate expiry.
SELECT e.name AS EndpointName,
       e.state_desc,
       e.role_desc,
       e.connection_auth_desc,
       e.encryption_algorithm_desc,
       t.port,
       t.ip_address,
       c.name AS CertificateName,
       c.expiry_date AS CertificateExpiry,
       DATEDIFF(DAY, GETDATE(), c.expiry_date) AS DaysToCertificateExpiry
INTO #Result
FROM sys.database_mirroring_endpoints AS e
JOIN sys.tcp_endpoints AS t ON t.endpoint_id = e.endpoint_id
LEFT JOIN master.sys.certificates AS c ON c.certificate_id = e.certificate_id;

SELECT * FROM #Result;
