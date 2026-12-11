# SQL Server health check

**What it does:** SQL Server health check and audit scripts: plain T-SQL quick checks and a PowerShell audit.  
**Who it is for:** DBAs, IT staff and anyone who looks after a SQL Server.  
**Install:** download the zip from the [Releases page](https://github.com/MikeBennyhoff/sql-health-check/releases/latest) and unzip it. Nothing is installed on the server.  
**More:** [Free SQL Server Health Check](https://bps-corp.com/Free/SQLAuditDownload). SQL Server audits, monitoring and AI tools: [Bennyhoff Products and Services](https://bps-corp.com).

Two ways to find out what needs attention on a SQL Server. Nothing is installed on
the server.

| Folder | Use it when | You need |
|---|---|---|
| [`quick-check/`](quick-check) | You want a fast answer for one server | SSMS |
| [`full-audit/`](full-audit/README.md) | You want a thorough audit of one or more servers, saved to files | Windows PowerShell |

The quick-check scripts are plain T-SQL: open one in SSMS, run it, and read one list
of findings, most serious first. The rest of this page is about them.

## The quick check (`quick-check/`)

| Script | What it looks at | Where to run it |
|---|---|---|
| `SqlQuickCheck.sql` | Version and support dates, database state, backups, CHECKDB, settings, Availability Groups, files and disk space, tempdb, security, Agent jobs, blocking and performance, error logs | Any server |
| `Check-AvailabilityGroups.sql` | Replica and database health, failover readiness, how far secondaries are behind | The primary replica |
| `Check-LogShipping.sql` | Backup, copy and restore delay, jobs, recent errors | Primary, secondary or monitor server |
| `Check-LogShippingSpace.sql` | Drive space, how fast log backups grow, cleanup and retention | Primary and each secondary |

### Requirements

- SQL Server 2016 or later on a server or virtual machine. `SqlQuickCheck.sql` stops
  on Azure SQL Database and Azure SQL Managed Instance; the other three scripts have
  not been made for them.
- Run as `sysadmin`.

### Run it

1. Open the script in SQL Server Management Studio.
2. Optionally change the values in the `SETTINGS` block at the top.
3. Run the whole script. There are no `GO` batches.

### Read the results

Every script returns the same 11 columns: `#`, `RunDate`, `ServerName`,
`ServerVersion`, `Priority`, `Severity`, `Category`, `CheckName`, `DatabaseName`,
`Details` and `Recommendation`.

Priority 1 is Critical, 2 High, 3 Medium, 4 Low or information. To paste into Excel,
right-click the grid and choose **Copy with Headers**.

A recommendation is a suggestion, not a command. Read it and test it before you
change a production server.

## What the scripts do to your server

They report. They do not change settings, databases or jobs. Some recommendations
contain a command you could run (for example, to change a job owner); the script only
prints it.

Be aware that they:

- create temporary tables in `tempdb`;
- read with `READ UNCOMMITTED`;
- use `DBCC` commands and system procedures, some undocumented, such as `DBCC DBINFO`,
  `xp_readerrorlog` and `xp_fixeddrives`;
- test whether SQL logins have a blank password or one equal to the login name;
- can be slow on large databases if you turn on `@CheckFragmentation`.

## Handle the results with care

The output can contain server and database names, login names, client IP addresses,
host names, job names, file paths, error log messages and parts of query text, which
may include data. Remove what you must before you share it.

## No warranty

These scripts come as they are, under the [MIT License](LICENSE). A clean result does
not prove that a server is healthy.
