-- AG drift 4 of 6: linked servers (not replicated by the AG).
-- DRIFT-KEY: LinkedServer
-- DRIFT-COMPARE: product,provider,data_source,catalog,is_data_access_enabled,is_rpc_out_enabled,is_remote_login_enabled
SELECT s.name AS LinkedServer,
       s.product,
       s.provider,
       s.data_source,
       s.catalog,
       s.is_data_access_enabled,
       s.is_rpc_out_enabled,
       s.is_remote_login_enabled
INTO #Result
FROM sys.servers AS s
WHERE s.is_linked = 1;

SELECT * FROM #Result;
