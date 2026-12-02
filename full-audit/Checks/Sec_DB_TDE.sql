-- Security 13 of 15: transparent data encryption state of every database, and the certificate that protects it.
-- Read-only.
-- SUMMARY-ROWS: 20
SELECT d.name AS DatabaseName, d.is_encrypted AS IsEncrypted,
       CASE e.encryption_state WHEN 0 THEN N'No key' WHEN 1 THEN N'Unencrypted' WHEN 2 THEN N'Encryption in progress' WHEN 3 THEN N'Encrypted'
            WHEN 4 THEN N'Key change in progress' WHEN 5 THEN N'Decryption in progress' WHEN 6 THEN N'Protection change in progress' ELSE N'Unencrypted' END AS EncryptionState,
       e.key_algorithm AS KeyAlgorithm, e.key_length AS KeyLength, e.encryptor_type AS EncryptorType,
       c.name AS CertificateName, c.expiry_date AS CertificateExpiry, e.create_date AS KeyCreated, e.percent_complete AS PercentComplete
INTO #Result
FROM sys.databases AS d
LEFT JOIN sys.dm_database_encryption_keys AS e ON e.database_id = d.database_id
LEFT JOIN master.sys.certificates AS c ON c.thumbprint = e.encryptor_thumbprint
WHERE d.state_desc = 'ONLINE';

SELECT * FROM #Result;
