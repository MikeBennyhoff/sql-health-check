-- AG check 5: cluster, quorum, member votes and cluster networks (from SQL Server's view of the cluster).
CREATE TABLE #Result (
    Section nvarchar(20), ItemName nvarchar(256), ItemType nvarchar(60), State nvarchar(60),
    QuorumVotes int NULL, Detail nvarchar(400) NULL);

INSERT INTO #Result (Section, ItemName, ItemType, State)
SELECT N'Cluster', c.cluster_name, c.quorum_type_desc, c.quorum_state_desc
FROM sys.dm_hadr_cluster AS c;

INSERT INTO #Result (Section, ItemName, ItemType, State, QuorumVotes)
SELECT N'Member', m.member_name, m.member_type_desc, m.member_state_desc, m.number_of_quorum_votes
FROM sys.dm_hadr_cluster_members AS m;

INSERT INTO #Result (Section, ItemName, ItemType, State, Detail)
SELECT N'Network', n.member_name,
       CASE WHEN n.is_public = 1 THEN N'public' ELSE N'private' END,
       CASE WHEN n.is_ipv4 = 1 THEN N'ipv4' ELSE N'ipv6' END,
       n.network_subnet_ip + N'/' + CAST(n.network_subnet_prefix_length AS nvarchar(5))
FROM sys.dm_hadr_cluster_networks AS n;

SELECT * FROM #Result;
