# Full SQL Server audit

A PowerShell runner and 149 T-SQL check files. It runs them against one or more SQL
Servers from your PC and writes one CSV file per check and server, a `Summary.md` and,
if you want it, a one-page `Summary.html`. Nothing is installed on the servers.

For a quick look at one server in SSMS, use [`../quick-check`](../quick-check) instead.

## Read this before you run it

- **What it writes to a server:** the checks only read, using temporary tables. With
  `-InstallKitToTempdb` (which the `Start-...cmd` files use), open-source diagnostic
  procedures from `Kit\` are created in `tempdb` for one check at a time and dropped
  straight afterwards. No user database or setting is changed, and `xp_cmdshell` is
  not used or enabled unless you add `-AllowXpCmdshell`.
- **See every statement first:** `Show-Queries.cmd` connects to nothing and writes all
  the SQL the full audit would send into one file.
- **Load:** some checks are heavy. `-FullAudit` and the `Start-Audit` launchers include
  `Index_Health_Check`, a DeepScan check, without asking. Try a test server first and choose a quiet time on
  production.
- **The results are sensitive.** They list server, database and login names,
  permissions, file paths, error log lines and query text. Keep them private.

## Requirements

- Windows PowerShell 5.1 or later.
- Network access to each server's SQL port. The connection accepts the server's
  certificate without verifying it, so run it only on a network you trust.
- A login on each server; `sysadmin` gives full coverage.
- SQL Server 2016 or later. Azure SQL Managed Instance is supported: checks that do not
  apply there are skipped and listed. Azure SQL Database is not supported.
- Python, only for `-GenerateFixes`.

## Run it

1. Download the folder. If Windows blocks the files, the `.cmd` launchers unblock them.
2. Edit `servers.txt`: one server per line.
3. Double-click `Test-Connections.cmd` to check that each server can be reached.
4. Double-click `Start-Audit-Summary.cmd` (the audit plus the one-page summary) or
   `Start-Audit.cmd` (the audit alone).

The results are in `Output\<date_time>\`. Read `Summary.md` first.

| Launcher | What it does |
|---|---|
| `Show-Queries.cmd` | Lists every SQL statement; runs nothing |
| `Test-Connections.cmd` | Connects and shows each server's version |
| `Start-Audit.cmd` | The audit, including the deeper checks |
| `Start-Audit-Summary.cmd` | The same, then the summary page |
| `Start-Audit-SqlLogin.cmd` | The audit with a SQL login |
| `Start-Audit-Entra.cmd` | The audit with a Microsoft Entra account (no MFA) |
| `Start-DeepScan.cmd` | Bigger index and statistics scan; asks before it starts |

Or run the script yourself:

```powershell
.\Run-SqlAudit.ps1 -ServerName sql01 -SummaryReport
```

## Useful options

| Option | What it does |
|---|---|
| `-ServerName a,b` | Check these servers; `servers.txt` is not read |
| `-FullAudit` | The normal and deeper checks, with the summary page; of the DeepScan only `Index_Health_Check`, which is heavy |
| `-Only Waits,OS_Disk_Space` | Run only these checks |
| `-Skip Index_Frag` | Leave checks out |
| `-DeepScan`, `-DeepScanOnly` | Run the bigger scan |
| `-SqlCredential (Get-Credential)` | Use a SQL login; the password is not saved |
| `-DiagnosticDatabase name` | Also look there for already installed procedures |
| `-GenerateFixes` | Write index change script files; nothing is run |
| `-OneAtATime` | One output folder per server |
| `-ConnectTimeoutSec 10` | Give up on an unreachable server sooner |

A check marked `*` in the summary was incomplete; the reason is listed under errors,
skips and warnings. Each check is one file in `Checks\`, so you can read it, change it
or add your own.

Recommendations and generated scripts are suggestions. Review and test them before you
change a server.

## Third-party code

`Kit\` holds unchanged copies of other people's open-source procedures, under the MIT
license, with their notices:

- `sp_Blitz`, `sp_BlitzBackups`, `sp_BlitzCache`, `sp_BlitzIndex`, `sp_BlitzLock` and
  `sp_ineachdb`: the First Responder Kit by Brent Ozar Unlimited
  ([`Kit/LICENSE.md`](Kit/LICENSE.md)). `Tools/SqlServerVersions.sql` comes from the
  same kit.
- `sp_HealthParser`, `sp_PressureDetector` and `sp_QuickieStore`: Erik Darling,
  Darling Data ([`Kit/LICENSE_DarlingData.md`](Kit/LICENSE_DarlingData.md)).

Everything else is under the [MIT License](../LICENSE).
