-- AG check 3: listeners (DNS name, port, IPs, subnets).
SELECT ag.name AS AGName,
       l.dns_name,
       l.port,
       l.is_conformant,
       l.ip_configuration_string_from_cluster,
       lia.ip_address,
       lia.ip_subnet_mask,
       lia.is_dhcp,
       lia.state_desc AS ip_state_desc
INTO #Result
FROM sys.availability_group_listeners AS l
JOIN sys.availability_groups AS ag ON ag.group_id = l.group_id
LEFT JOIN sys.availability_group_listener_ip_addresses AS lia ON lia.listener_id = l.listener_id;

SELECT * FROM #Result;
