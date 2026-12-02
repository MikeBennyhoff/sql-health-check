<#
.SYNOPSIS
    Read-only SQL Server audit, run from this PC. Nothing is installed on the target servers.

.DESCRIPTION
    For every server in servers.txt it connects (Windows auth by default), runs each Checks\*.sql file as an
    ad hoc batch, then moves to the next server. One run covers every server in the list: all checks on server 1, then server 2, and so on.
    A server that cannot be reached is logged and the run continues. Each server's files are saved the moment that server finishes.
    Results are written under <OutRoot>\<yyyy-MM-dd_HHmm>\ :
        <Check>_<Server>.csv   one file per check and server, e.g. Waits_SQL01.csv (ServerLabel / ServerName / CaptureDate first)
                              add -CombinedCsv to also get <Check>.csv with all servers together
        RunLog.csv    one row per server and check: status, rows, seconds, message (RunLog_<server>.csv: the same for one server)
        Summary.md    short report to paste: server list, status matrix, errors/skips, headline checks (Summary_<server>.md: one server only)

    The checks only read. They use #temp tables inside the session and never create objects in a user database. With -InstallKitToTempdb,
    diagnostic procedures from Kit\ are created in tempdb for one check at a time and dropped. xp_cmdshell is never enabled, and is used only
    with -AllowXpCmdshell on a server where it is already on.

.EXAMPLE
    .\Run-SqlAudit.ps1 -ShowQueries             # connect to nothing: write every SQL statement the full audit sends to Output\Queries_<time>.sql and open it
    .\Run-SqlAudit.ps1 -TestConnection          # connect to each server, show version/edition/sysadmin, run nothing
    .\Run-SqlAudit.ps1                          # run everything
    .\Run-SqlAudit.ps1 -Only Waits,OS_Disk_Space -Server SQL01
    .\Run-SqlAudit.ps1 -Skip Index_Frag,Stats_Snapshot1     # skip the slow ones
#>
[CmdletBinding()]
param(
    [string]$ServerList,                     # default: servers.txt next to this script
    [string]$ChecksDir,                      # default: Checks\ next to this script
    [string]$OutRoot,                        # default: an Output folder next to this script
    [string[]]$Server,                       # run only these hosts from the list
    [Alias('Servers')][string[]]$ServerName, # run these hosts directly: no servers.txt is read or needed. Comma-separated for more than one
    [switch]$FullAudit,                      # the whole audit (all default and deep-check files, with the diagnostic procedures made in tempdb one check at a time and dropped straight after) but NOT the rest of the DeepScan (Index_Health_Check, a heavy one, is included); then the one-page Summary.html is opened
    [switch]$NoOpen,                         # with -SummaryReport / -FullAudit: write Summary.html and print where it is, but do not open the browser
    [switch]$ShowQueries,                    # connect to nothing and run nothing: write every SQL statement this run would send (the checks in full, the few fixed queries, and which First Responder Kit files would be created in tempdb) to one readable Queries_<time>.sql file and open it in Notepad. On its own it lists what -FullAudit runs; add -DeepScan / -Only / -IncludeOptIn to list that run instead
    [string[]]$Only,                         # run only these checks (file names without .sql)
    [string[]]$Skip,                         # skip these checks
    [switch]$InstallKitToTempdb,             # for a check that needs a First Responder Kit proc: always create the shipped copy in tempdb from Kit\ for that check only, then drop it (a copy already on the server is never used)
    [string[]]$IncludeOptIn,                 # also run these opt-in checks (files marked '-- OPT-IN', for example Server_Health_Deep); they are off by default
    [switch]$DeepScan,                       # the bigger, slower scan: also runs every check marked '-- DEEPSCAN' (page-level fragmentation, Query Store and plan XML reads, compression estimates...). Prints an estimate and asks to confirm first
    [switch]$DeepScanOnly,                   # run ONLY the DeepScan checks (implies -DeepScan), e.g. for an index review after a normal audit
    [switch]$AssumeYes,                      # with -DeepScan: do not ask for confirmation (scripted runs)
    [switch]$SummaryReport,                  # after the run, write Summary.html into the run folder and open it: counts of problems with backups, settings and security, availability groups and space and speed, how serious they are and what happens if they are not fixed (Tools\New-AuditSummary.ps1; reads the CSV files only)
    [switch]$GenerateFixes,                  # after the run, write the index fix SCRIPT FILES (disable / restore / drop batches, merges, new-index proposals, statistics) into <run folder>\Fixes_<server>. Needs Python; nothing is run on any server
    [int]$CommandTimeoutSec = 900,
    [int]$ConnectTimeoutSec = 30,            # an unreachable server costs this long before it is logged and skipped
    [int]$SummaryRows = -1,                  # -1 = use each check's own SUMMARY-ROWS header; N = show N rows per server for every check
    [switch]$TestConnection,
    [switch]$OneAtATime,                     # run each server as its own separate pass: own Output folder and own Summary.md per server
    [switch]$PauseBetweenServers,            # with -OneAtATime: wait for Enter after each server so you can read its Summary first
    [Alias('BlitzDatabase')][string]$DiagnosticDatabase,                  # database that holds sp_Blitz (default: only master is searched, so a user database cannot plant one)
    [switch]$AllowXpCmdshell,               # let checks that run OS commands through xp_cmdshell (only sp_Blitz) run where it is already enabled
    [string]$ExecuteAsLogin,                # test aid: run every check while impersonating this login, to see what a limited login can and cannot read
    [switch]$CombinedCsv,                    # also write <Check>.csv with all servers together (default: per-server files only)
    [System.Management.Automation.PSCredential]$SqlCredential,  # SQL login for all servers; default is Windows auth
    [ValidateSet('Windows', 'SqlPassword', 'EntraPassword', 'EntraIntegrated')]
    [string]$Authentication             # how to sign in. Default: SqlPassword when -SqlCredential is given, else Windows.
                                        # EntraPassword = a Microsoft Entra account and its password, given in -SqlCredential (no MFA).
                                        # EntraIntegrated = the account signed in to this PC, through Entra (domain synced or federated to Entra).
                                        # The Entra options are for Azure SQL Managed Instance, which has no Windows logins. An account that must use MFA cannot be used.
)

$ErrorActionPreference = 'Stop'
$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
# With powershell -File, "-Only A,B" arrives as the single string "A,B"; split it so both styles work.
foreach ($n in 'Server', 'ServerName', 'Only', 'Skip', 'IncludeOptIn') {
    $v = Get-Variable -Name $n -ValueOnly
    if ($v) { Set-Variable -Name $n -Value @($v | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ }) }
}
if (-not $ServerList) { $ServerList = Join-Path $scriptDir 'servers.txt' }
$script:AuthMode = if ($Authentication) { $Authentication } elseif ($SqlCredential) { 'SqlPassword' } else { 'Windows' }
if ($ShowQueries -and -not ($FullAudit -or $DeepScan -or $DeepScanOnly -or $Only -or $IncludeOptIn)) { $FullAudit = $true }
if ($script:AuthMode -in 'SqlPassword', 'EntraPassword' -and -not $SqlCredential -and -not $ShowQueries) { $SqlCredential = Get-Credential -Message "Sign-in for $($script:AuthMode -replace 'Entra', 'Microsoft Entra ' -replace 'SqlPassword', 'the SQL login') (user name and password)" }
if ($FullAudit) {
    if ($DeepScan -or $DeepScanOnly) { throw '-FullAudit does not include the DeepScan; run the DeepScan separately.' }
    $SummaryReport = $true
    $InstallKitToTempdb = $true
    if (-not $IncludeOptIn) { $IncludeOptIn = @('Server_Health_Deep','Index_Health_Check','Query_Cache_Check','Backup_Risk_Check','Deadlock_Check','Memory_Per_Database','DD_QuickieStore','DD_Health_Deadlocks','DD_Pressure_Disk','DD_Pressure_Memory','DD_Pressure_Cpu') }
}
if (-not $ChecksDir)  { $ChecksDir  = Join-Path $scriptDir 'Checks' }
if (-not $OutRoot)    { $OutRoot    = Join-Path $scriptDir 'Output' }
$started = Get-Date
$stamp   = $started.ToString('yyyy-MM-dd HH:mm:ss')

# ---------------------------------------------------------------- inputs
if ($ShowQueries) { $ServerName = @('(no server: -ShowQueries)') }
if (-not $ServerName -and -not $Server -and -not $TestConnection -and -not (Test-Path -LiteralPath $ServerList) -and [Environment]::UserInteractive) {
    Write-Host ''
    Write-Host 'Which SQL Server should be checked?' -ForegroundColor Cyan
    Write-Host 'Type the name you use to connect in SQL Server Management Studio (for example  sql01  or  sql01\INSTANCE  or  sql01:1433).'
    $typed = (Read-Host 'Server name').Trim()
    if ($typed -notmatch '^[A-Za-z0-9._\\:,-]+$') { throw 'That is not a valid server name. Run the check again and type the name only.' }
    $ServerName = @($typed -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
}
if ($ServerName) {
    # hosts typed on the command line: servers.txt is not read
    $servers = @(foreach ($h in $ServerName) { [pscustomobject]@{ Host = $h; Label = $h } })
} else {
if (-not (Test-Path -LiteralPath $ServerList)) { throw "Server list not found: $ServerList (or name the server with -ServerName)" }
$servers = @(foreach ($line in Get-Content -LiteralPath $ServerList) {
    $t = $line.Trim()
    if (-not $t -or $t.StartsWith('#')) { continue }
    $parts = $t.Split(',', 2)
    $h = $parts[0].Trim()
    $l = if ($parts.Count -gt 1 -and $parts[1].Trim()) { $parts[1].Trim() } else { $h }
    [pscustomobject]@{ Host = $h; Label = $l }
})
if ($Server) { $servers = @($servers | Where-Object { $Server -contains $_.Host -or $Server -contains $_.Label }) }
}
# the same host twice would run twice and double its rows; keep the first entry
$seenHosts = @{}
$servers = @($servers | Where-Object {
    $k = $_.Host.ToLower()
    if ($seenHosts.ContainsKey($k)) { Write-Warning "Duplicate server '$($_.Host)' in the list: ignoring the second entry."; $false }
    else { $seenHosts[$k] = $true; $true }
})
if ($servers.Count -eq 0) { throw 'No servers to run.' }

# two servers with the same label (or labels that become the same file name) would overwrite each other's CSV files
$labelClash = @($servers | Group-Object { (($_.Label -replace '[\\/:*?"<>|\s]+', '_').Trim('_')).ToLower() } | Where-Object { $_.Count -gt 1 })
if ($labelClash.Count -gt 0) { throw ("These servers have the same label (or labels that give the same file name), give each its own label in servers.txt: " + (($labelClash | ForEach-Object { ($_.Group | ForEach-Object { $_.Host }) -join ' & ' }) -join '; ')) }

# Checks that do not apply to Azure SQL Managed Instance. On a Managed Instance they are skipped with this reason instead of run.
$miAg     = 'high availability is built in and run by Azure; there are no availability groups or Windows cluster to check'
$miBackup = 'Azure takes the full, differential and log backups automatically and does not record them in msdb, so the backup history on the server is not the real picture'
$NotOnMI = @{
    Backup_Details = $miBackup; Backup_Restore_Chain = $miBackup; Backup_Location_Safety = $miBackup; Recovery_Objectives = $miBackup
    Backup_Risk_Check = $miBackup; Backups_IO_Frozen = $miBackup; DB_Growth_Trend = $miBackup; Growth_Forecast = $miBackup
    OS_Disk_Space          = 'storage is managed by Azure; there are no drives to check (the instance storage limit is set in Azure)'
    VM_Platform            = 'the host is run by Azure'
    Inventory_Components   = 'Azure runs the host, so there are no other SQL Server services on it to list (its registry read fails on a Managed Instance)'
    Config_Hardening       = 'memory, file initialization, power plan and startup settings are run by Azure'
    Sec_Service_Accounts   = 'Azure runs the SQL Server services'
    Licensing_Facts        = 'licensed per vCore through the Azure subscription'
    Edition_Features       = 'there is no edition to choose on a Managed Instance'
    TempDB_Config          = 'tempdb always has 12 data files and its layout cannot be changed'
    Error_Log_Hygiene      = 'the number of error logs kept cannot be changed'
    EventLog               = 'the error log is filled with internal Azure entries, so a failure scan of it is not meaningful'
    Alerts_Operators       = 'SQL Agent alerts are not supported on a Managed Instance'
    Orphaned_Windows_Logins = 'Windows logins are not supported on a Managed Instance'
}
# AG_Drift_Config / _Logins / _LinkedServers / _TraceFlags / _Jobs are NOT here: they are whole-server inventories (the report reads
# sp_configure, logins and linked servers from them) and run on any server, a Managed Instance included.
foreach ($n in 'AG_Backups', 'AG_Cluster', 'AG_Config', 'AG_Database_Health', 'AG_Drift_Databases', 'AG_Endpoint', 'AG_Failover_History',
               'AG_Listeners', 'AG_Perf_Counters', 'AG_Replicas', 'AG_Waits') { $NotOnMI[$n] = $miAg }

# a check skipped because it does not apply to a Managed Instance is not a problem with the audit
function Test-Problem($r) { $r.Status -ne 'OK' -and -not ([string]$r.Message).StartsWith('Not applicable on Azure SQL Managed Instance') }

function Get-CheckMeta([string]$sql) {
    $meta = @{ RequiresProc = $null; SummaryRows = 0; DriftKey = $null; DriftCompare = @(); SkipIfShellOn = $false; OptIn = $false; DeepScan = $false; EstSeconds = 0; Load = ''; ResultSet = 'last'; ResultColumn = $null; DropColumns = @(); KitAlso = @() }
    foreach ($line in ($sql -split "`r?`n")) {
        if ($line -match '^\s*--\s*SKIP-IF-XPCMDSHELL-ON') { $meta.SkipIfShellOn = $true; continue }
        if ($line -match '^\s*--\s*OPT-IN\b') { $meta.OptIn = $true; continue }
        if ($line -match '^\s*--\s*DEEPSCAN\b') { $meta.DeepScan = $true; continue }           # part of the -DeepScan group: off unless -DeepScan (or the check is named)
        if ($line -match '^\s*--\s*EST-SECONDS\s*:\s*(\d+)') { $meta.EstSeconds = [int]$Matches[1]; continue }   # typical seconds on a mid-size server; shown before a DeepScan starts
        if ($line -match '^\s*--\s*LOAD\s*:\s*(\S+)') { $meta.Load = $Matches[1]; continue }                     # Medium or Heavy, shown before a DeepScan starts
        if ($line -match '^\s*--\s*KIT-ALSO\s*:\s*(.+)$') { $meta.KitAlso = @($Matches[1].Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ }); continue }
        if ($line -match '^\s*--\s*RESULT-SET\s*:\s*with\s+(\S+)') { $meta.ResultColumn = $Matches[1]; continue }   # a procedure that returns many tables: keep the first one that has this column
        if ($line -match '^\s*--\s*RESULT-SET\s*:\s*(first|last)') { $meta.ResultSet = $Matches[1]; continue }
        if ($line -match '^\s*--\s*DROP-COLUMNS\s*:\s*(.+)$') { $meta.DropColumns = @($Matches[1].Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ }); continue }
        if     ($line -match '^\s*--\s*REQUIRES-PROC\s*:\s*(\S+)')  { $meta.RequiresProc = $Matches[1] }
        elseif ($line -match '^\s*--\s*SUMMARY-ROWS\s*:\s*(\d+)')   { $meta.SummaryRows  = [int]$Matches[1] }
        elseif ($line -match '^\s*--\s*DRIFT-KEY\s*:\s*(\S+)')      { $meta.DriftKey     = $Matches[1] }
        elseif ($line -match '^\s*--\s*DRIFT-COMPARE\s*:\s*(\S+)')  { $meta.DriftCompare = @($Matches[1].Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ }) }
        elseif ($line.Trim() -and $line -notmatch '^\s*--')          { break }
    }
    $meta
}

# the checks: every .sql file in the Checks folder
function Read-CheckSources {
    foreach ($f in @(Get-ChildItem -LiteralPath $ChecksDir -Filter *.sql | Sort-Object Name)) { [pscustomobject]@{ Name = [IO.Path]::GetFileNameWithoutExtension($f.Name); Text = [IO.File]::ReadAllText($f.FullName) } }
}
$checks = @(Read-CheckSources | ForEach-Object { [pscustomobject]@{ Name = $_.Name; Sql = $_.Text; Meta = (Get-CheckMeta $_.Text) } })
if ($DeepScanOnly) { $DeepScan = $true }
# opt-in checks are heavy or slow; they run only when asked for by name (-Only or -IncludeOptIn).
# DeepScan checks (-- DEEPSCAN) run when -DeepScan is given, or when named, like opt-in checks.
$checks = @($checks | Where-Object {
    $named = ($IncludeOptIn -contains $_.Name) -or ($Only -contains $_.Name)
    if ($_.Meta.DeepScan) { return ($DeepScan -or $named) }
    if ($_.Meta.OptIn)    { return ($named) }
    return $true
})
if ($DeepScanOnly) { $checks = @($checks | Where-Object { $_.Meta.DeepScan }) }
if ($Only) { $checks = @($checks | Where-Object { $Only -contains $_.Name }) }
if ($Skip) { $checks = @($checks | Where-Object { $Skip -notcontains $_.Name }) }
if ($checks.Count -eq 0 -and -not $TestConnection) { throw 'No checks to run.' }

# ---------------------------------------------------------------- DeepScan: say what it will cost, and ask, before touching a server
if ($DeepScan -and -not $TestConnection -and -not $ShowQueries) {
    $deep = @($checks | Where-Object { $_.Meta.DeepScan })
    if ($deep.Count -gt 0) {
        $perServer = 0; foreach ($d in $deep) { $perServer += [int]$d.Meta.EstSeconds }
        Write-Host ''
        Write-Host '== DeepScan ==' -ForegroundColor Yellow
        Write-Host 'The bigger scan reads far more than a normal run (page-level index statistics, Query Store history, query plans) and can be slow on a busy or very large server.'
        Write-Host 'It only reads, but it adds load: run it in a quiet window. Estimates are for a mid-size server; a large one takes longer.'
        foreach ($d in $deep) { Write-Host ('  {0,-34} {1,-7} about {2,4} s' -f $d.Name, $d.Meta.Load, $d.Meta.EstSeconds) }
        Write-Host ('  {0} DeepScan check(s), about {1:N0} min per server, {2:N0} min for {3} server(s) at least.' -f $deep.Count, [math]::Ceiling($perServer / 60.0), [math]::Ceiling($perServer * $servers.Count / 60.0), $servers.Count) -ForegroundColor Yellow
        if ($DeepScanOnly) { Write-Host 'Only the DeepScan checks will run.' } else { Write-Host 'The normal checks run as well.' }
        if (-not $AssumeYes) {
            $ans = Read-Host 'Type YES to start the DeepScan (anything else stops here)'
            if ($ans -cne 'YES') { Write-Host 'DeepScan not started.'; return }
        }
    }
}

# ---------------------------------------------------------------- helpers
# First Responder Kit procs shipped in Kit\ (MIT license, see Kit\LICENSE.md). Created in tempdb only when -InstallKitToTempdb is given,
# for the one check that needs them, and dropped again straight afterwards.
function Install-KitProc($cn, [string]$file) {
    $cn.ChangeDatabase('tempdb')
    foreach ($b in [regex]::Split([IO.File]::ReadAllText($file), '(?im)^\s*GO\s*$')) {
        if ($b.Trim()) { $c = $cn.CreateCommand(); $c.CommandTimeout = 300; $c.CommandText = $b; [void]$c.ExecuteNonQuery() }
    }
}
function Remove-KitProc([string]$hostName, [string]$proc) {
    $c2 = Open-Server $hostName
    try {
        $c2.ChangeDatabase('tempdb')
        $d = $c2.CreateCommand(); $d.CommandTimeout = 60
        $d.CommandText = "IF OBJECT_ID(N'dbo.$proc') IS NOT NULL DROP PROCEDURE dbo.[$proc];"
        [void]$d.ExecuteNonQuery()
    } finally { $c2.Dispose() }
}

$script:Msgs = New-Object System.Collections.Generic.List[object]

function Open-Server([string]$hostName) {
    $b = New-Object System.Data.SqlClient.SqlConnectionStringBuilder
    # PowerShell exposes the builder as a dictionary, so use the connection-string keywords, not the property names.
    # servers.txt uses a comma before the label, so a port is written host:1433 (SQL Server wants host,1433)
    $b['Data Source'] = ($hostName -replace '^([^:\[\]]+):(\d+)$', '$1,$2')
    $b['Initial Catalog'] = 'master'
    $b['Application Name'] = 'SqlAudit'
    $b['Connect Timeout'] = $ConnectTimeoutSec
    $b['TrustServerCertificate'] = $true
    # a pooled connection that is still impersonating (EXECUTE AS) breaks when reused ("session is in the kill state")
    if ($ExecuteAsLogin) { $b['Pooling'] = $false }
    switch ($script:AuthMode) {
        'Windows'         { $b['Integrated Security'] = $true }
        'EntraIntegrated' { $b['Authentication'] = 'Active Directory Integrated' }
        default {
            # SqlPassword / EntraPassword: user name and password from -SqlCredential
            if ($script:AuthMode -eq 'EntraPassword') { $b['Authentication'] = 'Active Directory Password' }
            $b['User ID']  = $SqlCredential.UserName
            $b['Password'] = $SqlCredential.GetNetworkCredential().Password
        }
    }
    $cn = New-Object System.Data.SqlClient.SqlConnection $b.ConnectionString
    $handler = [System.Data.SqlClient.SqlInfoMessageEventHandler] {
        param($sender, $e)
        foreach ($er in $e.Errors) { $script:Msgs.Add([pscustomobject]@{ Class = [int]$er.Class; Number = [int]$er.Number; Text = [string]$er.Message }) }
    }
    $cn.add_InfoMessage($handler)
    $cn.FireInfoMessageEventOnUserErrors = $true
    try { $cn.Open() }
    catch {
        # Entra sign-in in Windows PowerShell's built-in SQL client needs adalsql.dll, which most PCs do not have
        if ($script:AuthMode -like 'Entra*' -and (Get-RootMessage $_.Exception) -match 'adalsql') {
            throw 'Microsoft Entra sign-in needs the "Microsoft Active Directory Authentication Library for SQL Server" (adalsql.dll) on this PC, and it is not installed. Sign in with a SQL login instead (Start-Audit-SqlLogin.cmd).'
        }
        throw
    }
    $cn
}

$metaSql = @'
SELECT @@SERVERNAME AS ServerName,
       CAST(SERVERPROPERTY('ProductVersion') AS nvarchar(50)) AS Version,
       CAST(SERVERPROPERTY('Edition') AS nvarchar(128)) AS Edition,
       ISNULL(IS_SRVROLEMEMBER('sysadmin'), 0) AS IsSysadmin,
       CAST(SERVERPROPERTY('EngineEdition') AS int) AS EngineEdition;
'@
$xpCmdshellSql = "SELECT CAST(value_in_use AS int) FROM sys.configurations WHERE name = 'xp_cmdshell'"

function Get-Meta($cn) {
    $cmd = $cn.CreateCommand()
    $cmd.CommandTimeout = 60
    $cmd.CommandText = $metaSql
    $ds = New-Object System.Data.DataSet
    [void](New-Object System.Data.SqlClient.SqlDataAdapter($cmd)).Fill($ds)
    $ds.Tables[0].Rows[0]
}

$findProcSql = @'
DECLARE @n sysname, @sql nvarchar(max), @f int, @found sysname = NULL;
-- Only look where the operator allows (master, plus -DiagnosticDatabase): a database owner must not be able to plant a proc of that
-- name that then runs as the audit login.
DECLARE c CURSOR LOCAL FAST_FORWARD FOR
    SELECT name FROM sys.databases
    WHERE state_desc = 'ONLINE' AND HAS_DBACCESS(name) = 1
      AND name IN (SELECT LTRIM(RTRIM(value)) FROM STRING_SPLIT(@dbs, N','))
    ORDER BY CASE WHEN name = 'master' THEN 0 ELSE 1 END, name;
OPEN c; FETCH NEXT FROM c INTO @n;
WHILE @@FETCH_STATUS = 0 AND @found IS NULL
BEGIN
    SET @f = 0;
    SET @sql = N'SELECT @f = COUNT(*) FROM ' + QUOTENAME(@n) + N'.sys.procedures WHERE name = @p AND schema_id = 1';
    BEGIN TRY EXEC sp_executesql @sql, N'@p sysname, @f int OUTPUT', @p = @proc, @f = @f OUTPUT; END TRY
    BEGIN CATCH SET @f = 0; END CATCH
    IF @f > 0 SET @found = @n;
    FETCH NEXT FROM c INTO @n;
END
CLOSE c; DEALLOCATE c;
SELECT @found;
'@

# ---------------------------------------------------------------- -ShowQueries: write out everything this run would send, connect to nothing
if ($ShowQueries) {
    $bar = '-- ' + ('=' * 110)
    $sb = New-Object System.Text.StringBuilder
    function Add-Q([string]$s = '') { [void]$sb.AppendLine($s) }
    $what = if ($FullAudit) { 'the full audit (-FullAudit)' } elseif ($DeepScanOnly) { 'the DeepScan checks only' } elseif ($DeepScan) { 'the normal checks plus the DeepScan' } else { 'the checks named on the command line' }
    Add-Q $bar
    Add-Q '-- SQL HEALTH CHECK: every SQL statement this run would send to the server'
    Add-Q ("-- Written {0} by Run-SqlAudit.ps1 -ShowQueries. No server was connected to and nothing was run." -f (Get-Date -Format 'yyyy-MM-dd HH:mm'))
    Add-Q ("-- Run listed: {0}, {1} check(s)." -f $what, $checks.Count)
    Add-Q '--'
    Add-Q '-- What happens, in order, for each server:'
    Add-Q '--   1. It connects to master (Application Name = SqlAudit, so it is easy to spot in a trace or sp_who2) and runs the server-facts query in part A.'
    Add-Q '--   2. For each check in part C it opens a fresh connection and sends that check as one batch, with the short header in part B in front of it.'
    Add-Q '--   3. A check that needs a diagnostic procedure (part D) first has that procedure created in tempdb from the file in the Kit folder,'
    Add-Q '--      runs, and the procedure is dropped again straight afterwards. Nothing is created in any user database.'
    Add-Q '--   4. Results are written to CSV files on this PC. The summary is built from those files, on this PC.'
    Add-Q '--      Nothing is sent anywhere.'
    Add-Q '--'
    Add-Q '-- To watch it for yourself, start an Extended Events or Profiler trace filtered on Application Name = SqlAudit before you run the check.'
    Add-Q $bar
    Add-Q ''
    Add-Q '-- ===== A. Fixed queries ====='
    Add-Q ''
    Add-Q '-- A1. Server facts (version, edition, whether the login is sysadmin), once per server:'
    Add-Q $metaSql.Trim()
    Add-Q 'GO'
    Add-Q ''
    Add-Q '-- A2. Before a check that sp_Blitz could use to run operating-system commands: is xp_cmdshell already on? (If it is, that check is skipped. xp_cmdshell is never turned on.)'
    Add-Q ($xpCmdshellSql + ';')
    Add-Q 'GO'
    Add-Q ''
    Add-Q '-- A3. Before a check that needs a diagnostic procedure: is a copy already in master? (It is noted, never used: the shipped copy always is.) @proc = the procedure name, @dbs = N''master'''
    Add-Q 'DECLARE @proc sysname = N''sp_Blitz'', @dbs nvarchar(4000) = N''master'';'
    Add-Q $findProcSql.Trim()
    Add-Q 'GO'
    Add-Q ''
    Add-Q '-- A4. After that check: the diagnostic procedure is dropped from tempdb (one statement per procedure created):'
    Add-Q 'USE [tempdb];'
    Add-Q "IF OBJECT_ID(N'dbo.sp_Blitz') IS NOT NULL DROP PROCEDURE dbo.[sp_Blitz];"
    Add-Q 'GO'
    Add-Q ''
    Add-Q '-- ===== B. Header sent in front of every check ====='
    Add-Q '-- It only declares the label and time used to stamp each result row. ''MyServer'' stands for the server name you type.'
    Add-Q ''
    Add-Q "SET NOCOUNT ON;"
    Add-Q "DECLARE @C varchar(200) = N'MyServer', @ServerLabel varchar(200) = N'MyServer', @S varchar(200) = @@SERVERNAME, @DT datetime = GETDATE(), @DT_10 datetime;"
    Add-Q "SET @DT_10 = DATEADD(MINUTE, ROUND(DATEDIFF(MINUTE, 0, @DT) / 10.0, 0) * 10, 0);"
    Add-Q '-- (a check that uses a diagnostic procedure from part D also gets  USE [tempdb];  here)'
    Add-Q ''
    Add-Q '-- ===== C. The checks, in the order they run ====='
    Add-Q ''
    $kitUse = [ordered]@{}
    $n = 0
    foreach ($ck in $checks) {
        $n++
        Add-Q $bar
        Add-Q ("-- C{0}. {1}" -f $n, $ck.Name)
        if ($ck.Meta.RequiresProc) {
            $procs = @($ck.Meta.RequiresProc) + @($ck.Meta.KitAlso)
            Add-Q ("--     Uses, created in tempdb for this check only and dropped after: {0}  (see part D)" -f ($procs -join ', '))
            foreach ($p in $procs) { if (-not $kitUse.Contains($p)) { $kitUse[$p] = New-Object System.Collections.Generic.List[string] }; $kitUse[$p].Add($ck.Name) }
        }
        if ($ck.Meta.SkipIfShellOn) { Add-Q '--     Skipped when xp_cmdshell is already enabled on the server (query A2).' }
        if ($NotOnMI.ContainsKey($ck.Name)) { Add-Q ('--     Skipped on Azure SQL Managed Instance: ' + $NotOnMI[$ck.Name] + '.') }
        Add-Q $bar
        Add-Q $ck.Sql.TrimEnd()
        Add-Q 'GO'
        Add-Q ''
    }
    Add-Q '-- ===== D. Diagnostic procedures created in tempdb ====='
    if ($kitUse.Count -eq 0) {
        Add-Q '-- None in this run.'
    } else {
        Add-Q '-- These are well-known free, open-source diagnostic procedures, shipped unchanged in the Kit folder beside this script (read them there).'
        Add-Q '-- sp_Blitz* and sp_ineachdb: the First Responder Kit by Brent Ozar Unlimited. sp_HealthParser, sp_PressureDetector, sp_QuickieStore: Erik Darling (Darling Data).'
        Add-Q '-- Both are MIT licensed (Kit\LICENSE.md, Kit\LICENSE_DarlingData.md). Each is created in tempdb for the one check that needs it and dropped straight after (A4).'
        Add-Q ''
        foreach ($p in $kitUse.Keys) {
            $f = Join-Path (Join-Path $scriptDir 'Kit') ($p + '.sql')
            $sha = if (Test-Path -LiteralPath $f) { (Get-FileHash -LiteralPath $f -Algorithm SHA256).Hash } else { '(file not found)' }
            Add-Q ("--   Kit\{0}.sql   used by: {1}" -f $p, ($kitUse[$p] -join ', '))
            Add-Q ("--       SHA-256 {0}" -f $sha)
        }
    }
    Add-Q ''
    Add-Q '-- End of list.'
    if (-not (Test-Path -LiteralPath $OutRoot)) { [void](New-Item -ItemType Directory -Path $OutRoot) }
    $qPath = Join-Path $OutRoot ('Queries_' + $started.ToString('yyyy-MM-dd_HHmmss') + '.sql')
    [IO.File]::WriteAllText($qPath, $sb.ToString(), (New-Object System.Text.UTF8Encoding($false)))
    Write-Host ''
    Write-Host ("Every SQL statement this check would send ({0} check(s)) is in:" -f $checks.Count) -ForegroundColor Cyan
    Write-Host "  $qPath"
    Write-Host 'No server was connected to and nothing was run.'
    if (-not $NoOpen) { try { Start-Process -FilePath 'C:\Windows\notepad.exe' -ArgumentList ('"{0}"' -f $qPath) } catch { } }
    return
}

function ConvertTo-Rows($dt, [string]$label, [string]$serverName, [string]$captured) {
    $cols = @($dt.Columns | ForEach-Object { $_.ColumnName })
    $has = @{}
    foreach ($c in $cols) { $has[$c.ToLower()] = $true }
    foreach ($r in $dt.Rows) {
        $o = [ordered]@{}
        if (-not $has.ContainsKey('serverlabel')) { $o['ServerLabel'] = $label }
        if (-not $has.ContainsKey('servername'))  { $o['ServerName']  = $serverName }
        if (-not $has.ContainsKey('capturedate')) { $o['CaptureDate'] = $captured }
        foreach ($c in $cols) {
            $v = $r[$c]
            if ($v -is [System.DBNull]) { $v = $null }
            $o[$c] = $v
        }
        [pscustomobject]$o
    }
}

function Get-RootMessage($ex) { while ($ex.InnerException) { $ex = $ex.InnerException }; $ex.Message }

function Format-Cell($v, [int]$max = 40) {
    if ($null -eq $v) { return '' }
    if ($v -is [datetime]) { $s = $v.ToString('yyyy-MM-dd HH:mm') }
    elseif ($v -is [double] -or $v -is [single] -or $v -is [decimal]) { $s = ([math]::Round([double]$v, 2)).ToString() }
    else { $s = [string]$v }
    $s = ($s -replace '[\r\n\t]+', ' ' -replace '\|', '/').Trim()
    if ($s.Length -gt $max) { $s = $s.Substring(0, $max - 3) + '...' }
    $s
}

# ---------------------------------------------------------------- one server at a time
# Each server is run by this same script as a separate pass, so each gets its own Output folder and Summary.md.
# Note: the comparison between AG replicas (drift) needs the replicas in the same run, so run those together with -Server A,B.
if ($OneAtATime -and $servers.Count -gt 1 -and -not $TestConnection) {
    $n = 0
    foreach ($s in $servers) {
        $n++
        Write-Host ''
        Write-Host ("===== Server {0} of {1}: {2} =====" -f $n, $servers.Count, $s.Host) -ForegroundColor Cyan
        $p = @{}
        foreach ($k in $PSBoundParameters.Keys) { $p[$k] = $PSBoundParameters[$k] }
        [void]$p.Remove('OneAtATime'); [void]$p.Remove('PauseBetweenServers')
        if ($ServerName) { $p['ServerName'] = @($s.Host) } else { $p['Server'] = @($s.Host) }
        $p['ServerList'] = $ServerList
        & $PSCommandPath @p
        if ($PauseBetweenServers -and $n -lt $servers.Count) { [void](Read-Host 'Press Enter to run the next server (Ctrl+C to stop here)') }
    }
    return
}

# ---------------------------------------------------------------- test mode
if ($TestConnection) {
    foreach ($srv in $servers) {
        try {
            $cn = Open-Server $srv.Host
            $m = Get-Meta $cn
            $ed = if ($m.EngineEdition -isnot [System.DBNull] -and [int]$m.EngineEdition -eq 8) { 'Azure SQL Managed Instance' } else { $m.Edition }
            Write-Host ("OK    {0,-16} {1}  {2}  sysadmin={3}" -f $srv.Host, $m.Version, $ed, $m.IsSysadmin)
            $cn.Dispose()
        } catch {
            Write-Host ("FAIL  {0,-16} {1}" -f $srv.Host, $_.Exception.Message) -ForegroundColor Red
        }
    }
    return
}

# ---------------------------------------------------------------- run
$runDir = Join-Path $OutRoot $started.ToString('yyyy-MM-dd_HHmmss')    # seconds in the name: two runs never share a folder
$sfx = 1; $base = $runDir
while (Test-Path -LiteralPath $runDir) { $sfx++; $runDir = "{0}_{1}" -f $base, $sfx }
New-Item -ItemType Directory -Force -Path $runDir | Out-Null
Write-Host "Output folder: $runDir"
Write-Host ("{0} server(s), {1} check(s)" -f $servers.Count, $checks.Count)

$results    = @{}
$log        = New-Object System.Collections.Generic.List[object]
$serverInfo = New-Object System.Collections.Generic.List[object]

function Get-SafeName([string]$s) {
    $n = ($s -replace '[\\/:*?"<>|\s]+', '_').Trim('_')
    if ($n.Length -gt 60) { $n = $n.Substring(0, 60) }      # keep paths short; Windows stops at 260 characters
    $n
}
# A text cell that starts with = + - @ (or tab / CR) is run as a formula by Excel; prefix it with ' so it opens as text.
# (Remove the prefix again if you load the CSV into something else.)
function Write-SafeCsv([Parameter(ValueFromPipeline)]$Row, [string]$Path) {
    begin { $all = New-Object System.Collections.Generic.List[object] }
    process {
        if ($null -eq $Row) { return }
        $o = [ordered]@{}
        foreach ($p in $Row.PSObject.Properties) {
            $v = $p.Value
            if ($v -is [string] -and $v.Length -gt 0 -and ($v[0] -eq '=' -or $v[0] -eq '+' -or $v[0] -eq '-' -or $v[0] -eq '@' -or $v[0] -eq "`t" -or $v[0] -eq "`r")) { $v = "'" + $v }
            $o[$p.Name] = $v
        }
        $all.Add([pscustomobject]$o)
    }
    end { $all | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8 }
}
# Written as soon as a server finishes, so a stopped or crashed run keeps everything collected so far.
function Save-ServerData([string]$label) {
    foreach ($name in @($results.Keys)) {
        $rows = @($results[$name].ToArray() | Where-Object { $_.ServerLabel -eq $label })
        if ($rows.Count -gt 0) { $rows | Write-SafeCsv -Path (Join-Path $runDir ("{0}_{1}.csv" -f $name, (Get-SafeName $label))) }
    }
    $log | Write-SafeCsv -Path (Join-Path $runDir 'RunLog.csv')
    @($log | Where-Object { $_.Label -eq $label }) | Write-SafeCsv -Path (Join-Path $runDir ('RunLog_{0}.csv' -f (Get-SafeName $label)))
}
$srvNo = 0

foreach ($srv in $servers) {
    $srvNo++
    Write-Host ''
    Write-Host "== Server $srvNo of $($servers.Count): $($srv.Host) ==" -ForegroundColor Cyan
    $swServer = [Diagnostics.Stopwatch]::StartNew()
    $info = [pscustomobject]@{ Host = $srv.Host; Label = $srv.Label; ServerName = ''; Version = ''; Edition = ''; Sysadmin = ''; Note = ''; IsManagedInstance = $false }
    $serverInfo.Add($info)

    $cn = $null
    try {
        $cn = Open-Server $srv.Host
        $m = Get-Meta $cn
        $info.ServerName = [string]$m.ServerName
        $info.Version    = [string]$m.Version
        $info.Edition    = [string]$m.Edition
        # Azure SQL Managed Instance (EngineEdition 8) always reports version 12.0.2000.8, whatever engine it runs: the version gate must not apply to it
        $info.IsManagedInstance = ($m.EngineEdition -isnot [System.DBNull] -and [int]$m.EngineEdition -eq 8)
        if ($info.IsManagedInstance) { $info.Edition = 'Azure SQL Managed Instance' }
        $info.Sysadmin   = if ([int]$m.IsSysadmin -eq 1) { 'yes' } else { 'NO' }
        if ($info.Sysadmin -eq 'NO') { $info.Note = 'login is not sysadmin: error-log, registry and some DMV checks may fail' }
    } catch {
        $info.Note = 'connect failed: ' + (Get-RootMessage $_.Exception)
        Write-Host "   $($info.Note)" -ForegroundColor Red
        foreach ($ck in $checks) {
            $log.Add([pscustomobject]@{ Server = $srv.Host; Label = $srv.Label; Check = $ck.Name; Status = 'ERROR'; Rows = 0; Seconds = 0; Message = $info.Note })
        }
        Save-ServerData $srv.Label
        continue
    }

    # Version gate: SQL Server 2016 is the oldest version this audit supports. On anything older, say so once instead of failing check by check.
    $major = 0; [void][int]::TryParse(($info.Version -split '\.')[0], [ref]$major)
    if ($major -gt 0 -and $major -lt 13 -and -not $info.IsManagedInstance) {
        $info.Note = "SQL Server version $($info.Version) is older than SQL Server 2016: not supported, no checks were run"
        Write-Host "   $($info.Note)" -ForegroundColor Yellow
        foreach ($ck in $checks) {
            $log.Add([pscustomobject]@{ Server = $srv.Host; Label = $srv.Label; Check = $ck.Name; Status = 'SKIPPED'; Rows = 0; Seconds = 0; Message = $info.Note })
        }
        if ($cn) { $cn.Dispose() }
        Save-ServerData $srv.Label
        continue
    }

    $lbl = $srv.Label.Replace("'", "''")
    $asLogin = if ($ExecuteAsLogin) { "EXECUTE AS LOGIN = N'" + $ExecuteAsLogin.Replace("'", "''") + "';`n" } else { '' }
    $prelude = "SET NOCOUNT ON;`n$asLogin" + "DECLARE @C varchar(200) = N'$lbl', @ServerLabel varchar(200) = N'$lbl', @S varchar(200) = @@SERVERNAME, @DT datetime = GETDATE(), @DT_10 datetime;`nSET @DT_10 = DATEADD(MINUTE, ROUND(DATEDIFF(MINUTE, 0, @DT) / 10.0, 0) * 10, 0);`n"
    $serverName = if ($info.ServerName) { $info.ServerName } else { $srv.Host }

    $ckIdx = 0
    foreach ($ck in $checks) {
        $ckIdx++
        $sw = [Diagnostics.Stopwatch]::StartNew()
        for ($attempt = 1; $attempt -le 2; $attempt++) {
        $script:Msgs.Clear()
        $status = 'OK'; $rowCount = 0; $note = ''; $tempProc = $null
        try {
            $useDb = ''
            $skipReason = $null
            if ($info.IsManagedInstance -and $NotOnMI.ContainsKey($ck.Name)) {
                # The report reads this exact prefix to tell that the server is a Managed Instance: change both together.
                $skipReason = 'Not applicable on Azure SQL Managed Instance: ' + $NotOnMI[$ck.Name]
            } else {
                # Fresh connection per check: a #temp table made in a plain batch lives until the session ends,
                # so checks that reuse a name (#R, #Results) would otherwise collide. Pooling resets the session.
                if ($cn) { $cn.Dispose() }
                $cn = Open-Server $srv.Host
            }
            if (-not $skipReason -and $ck.Meta.SkipIfShellOn -and -not $AllowXpCmdshell) {
                $sh = $cn.CreateCommand(); $sh.CommandTimeout = 60
                $sh.CommandText = $xpCmdshellSql
                if ([int]$sh.ExecuteScalar() -eq 1) { $skipReason = 'xp_cmdshell is enabled on this server and this check would run operating-system commands through it (start with -AllowXpCmdshell to allow)' }
            }
            if (-not $skipReason -and $ck.Meta.RequiresProc) {
                $find = $cn.CreateCommand()
                $find.CommandTimeout = 120
                $find.CommandText = $findProcSql
                [void]$find.Parameters.AddWithValue('@proc', $ck.Meta.RequiresProc)
                [void]$find.Parameters.AddWithValue('@dbs', $(if ($DiagnosticDatabase) { "master,$DiagnosticDatabase" } else { 'master' }))
                $dbName = $find.ExecuteScalar()
                $kitFile = Join-Path $scriptDir ('Kit\' + $ck.Meta.RequiresProc + '.sql')
                if ($InstallKitToTempdb -and (Test-Path -LiteralPath $kitFile)) {
                    # The shipped copy is always the one used: a copy already on the server may be old or altered.
                    if ($dbName -and $dbName -isnot [System.DBNull]) { $note = "A copy of $($ck.Meta.RequiresProc) exists in [$dbName] on this server; it was not used." }
                    $dbName = $null
                }
                if ($null -eq $dbName -or $dbName -is [System.DBNull] -or -not $dbName) {
                    if ($InstallKitToTempdb -and (Test-Path -LiteralPath $kitFile)) {
                        $tempProc = @($ck.Meta.RequiresProc) + @($ck.Meta.KitAlso)       # set first: whatever was created is dropped even if a later install fails
                        Install-KitProc $cn $kitFile
                        foreach ($also in $ck.Meta.KitAlso) { Install-KitProc $cn (Join-Path (Join-Path $scriptDir 'Kit') ($also + '.sql')) }
                        $script:Msgs.Clear()
                        $useDb = "USE [tempdb];`n"
                    } else {
                        $skipReason = "$($ck.Meta.RequiresProc) is not installed in master$(if ($DiagnosticDatabase) { " or $DiagnosticDatabase" }) on this server (use -DiagnosticDatabase <name> to look in one more database, or -InstallKitToTempdb to create it in tempdb for this check only)"
                    }
                } else {
                    $useDb = "USE [" + ([string]$dbName).Replace(']', ']]') + "];`n"
                }
            }

            if ($skipReason) {
                $status = 'SKIPPED'; $note = $skipReason
            } else {
                $cmd = $cn.CreateCommand()
                $cmd.CommandTimeout = $CommandTimeoutSec
                $cmd.CommandText = $prelude + $useDb + $ck.Sql
                $ds = New-Object System.Data.DataSet
                [void](New-Object System.Data.SqlClient.SqlDataAdapter($cmd)).Fill($ds)

                if ($ck.Meta.ResultColumn -and -not $results.ContainsKey($ck.Name)) { $results[$ck.Name] = New-Object System.Collections.Generic.List[object] }
                $dt = $null
                if ($ds.Tables.Count -gt 0) {
                    if ($ck.Meta.ResultColumn) {
                        $pick = @($ds.Tables | Where-Object { $_.Columns.Contains($ck.Meta.ResultColumn) } | Select-Object -First 1)
                        if ($pick.Count -gt 0) { $dt = $pick[0] }
                    } else {
                        $dt = if ($ck.Meta.ResultSet -eq 'first') { ,$ds.Tables[0] } else { ,$ds.Tables[$ds.Tables.Count - 1] }   # the comma keeps PowerShell from unrolling the table into its rows
                    }
                }
                if ($null -ne $dt) {
                    foreach ($dc in $ck.Meta.DropColumns) { if ($dt.Columns.Contains($dc)) { [void]$dt.Columns.Remove($dc) } }
                    $rows = @(ConvertTo-Rows $dt $srv.Label $serverName $stamp)
                    if ($ck.Name -in 'Server_Health_Check', 'Server_Health_Deep') {
                        $rows = @($rows | Where-Object { $null -ne $_.Priority -and [int]$_.Priority -ge 1 -and [int]$_.Priority -le 250 })
                    }
                    $rowCount = $rows.Count
                    if (-not $results.ContainsKey($ck.Name)) { $results[$ck.Name] = New-Object System.Collections.Generic.List[object] }
                    if ($rowCount -gt 0) { $results[$ck.Name].AddRange($rows) }
                }

                $errs  = @($script:Msgs | Where-Object { $_.Class -gt 10 })
                # RAISERROR(...,10,1) warnings from the checks arrive as informational messages; ignore SQL Server's own routine
                # "Changed database context / language setting" notices (5701, 5703)
                # also routine noise: "Null value is eliminated by an aggregate" (8153) and the registry-read notice from xp_instance_regread
                $warns = @($script:Msgs | Where-Object { $_.Class -le 10 -and $_.Number -notin @(5701, 5703, 8153, 8625) -and -not (($ck.Name -in 'Server_Health_Deep', 'Index_Health_Check', 'Query_Cache_Check', 'Backup_Risk_Check', 'Deadlock_Check' -or $ck.Name -like 'DD_*') -and $_.Class -eq 0) -and $_.Text -and $_.Text -notlike 'RegQueryValueEx*' })
                if ($errs.Count -gt 0) {
                    $note = ($errs | ForEach-Object { $_.Text } | Select-Object -Unique) -join ' | '
                    $status = if ($rowCount -gt 0) { 'PARTIAL' } else { 'ERROR' }
                } elseif ($warns.Count -gt 0) {
                    # a warning from a check means part of the data could not be read (a database skipped, a source unavailable):
                    # the result is incomplete, so it must not look like a normal clean one
                    $note = ($warns | ForEach-Object { $_.Text }) -join ' | '
                    $status = 'PARTIAL'
                }
            }
        } catch {
            $status = 'ERROR'
            $note = $_.Exception.Message
        }
        if ($tempProc) {
            try {
                if ($cn) { $cn.Dispose(); $cn = $null }
                foreach ($tp in $tempProc) { Remove-KitProc $srv.Host $tp }
                $note = ($note + " (" + ($tempProc -join ', ') + " created in tempdb for this check and dropped afterwards)").Trim()
            } catch {
                $note = ($note + " WARNING: could not drop " + ($tempProc -join ', ') + " from tempdb on $($srv.Host): " + $_.Exception.Message).Trim()
                if ($status -eq 'OK') { $status = 'PARTIAL' }
            }
        }
        # a failover or restart can kill the session in the middle of a check: wait and try once more
        if ($status -eq 'ERROR' -and $rowCount -eq 0 -and $attempt -lt 2 -and $note -match 'kill state|transport-level|forcibly closed|connection is closed|severe error') { Start-Sleep -Seconds 5; continue }
        break
        }
        if ($attempt -gt 1 -and $status -ne 'ERROR') { $note = ('(retried once after a transient error) ' + $note).Trim() }
        $sw.Stop()
        if ($note.Length -gt 600) { $note = $note.Substring(0, 597) + '...' }
        $log.Add([pscustomobject]@{ Server = $srv.Host; Label = $srv.Label; Check = $ck.Name; Status = $status; Rows = $rowCount; Seconds = [math]::Round($sw.Elapsed.TotalSeconds, 1); Message = $note })
        $color = switch ($status) { 'OK' { 'Gray' } 'SKIPPED' { 'Yellow' } 'PARTIAL' { 'Yellow' } default { 'Red' } }
        Write-Host ("   [{5,3}/{6}] {0,-34} {1,-8} {2,7} rows {3,7}s  {4}" -f $ck.Name, $status, $rowCount, ([math]::Round($sw.Elapsed.TotalSeconds, 1)), $(if ($note) { $note.Substring(0, [math]::Min(90, $note.Length)) } else { '' }), $ckIdx, $checks.Count) -ForegroundColor $color
    }
    if ($cn) { $cn.Dispose() }
    $swServer.Stop()
    $info.Note = ($info.Note + ' ').Trim()
    Save-ServerData $srv.Label
    $mine = @($log | Where-Object { $_.Server -eq $srv.Host })
    Write-Host ("-- {0} done in {1:N0} s: {2} OK, {3} with problems; data saved." -f $srv.Host, $swServer.Elapsed.TotalSeconds, @($mine | Where-Object { $_.Status -eq 'OK' }).Count, @($mine | Where-Object { Test-Problem $_ }).Count) -ForegroundColor Green
}

# ---------------------------------------------------------------- write files
# (the per-server CSV files were already written as each server finished)
foreach ($name in $results.Keys) {
    if ($results[$name].Count -eq 0) { continue }
    if ($CombinedCsv) {
        $results[$name] | Write-SafeCsv -Path (Join-Path $runDir "$name.csv")
    }
}
$log | Write-SafeCsv -Path (Join-Path $runDir 'RunLog.csv')

# ---------------------------------------------------------------- Summary.md (all servers) and Summary_<server>.md (one each)
$elapsed = (Get-Date) - $started
function Write-AuditSummary($serverInfo, $log, $results, $servers, [string]$summaryPath) {
$sb = New-Object System.Text.StringBuilder
function Add-Line([string]$s = '') { [void]$sb.AppendLine($s) }

Add-Line "# SQL Audit - $($started.ToString('yyyy-MM-dd HH:mm'))"
Add-Line ''
Add-Line ("Run from {0} as {1}. {2} server(s), {3} check(s), {4:N0} s. Read-only$(if ($InstallKitToTempdb) { ' except the open-source diagnostic procedures created in tempdb for one check at a time and dropped straight afterwards' } else { ': nothing was created on the servers' })." -f $env:COMPUTERNAME, $env:USERNAME, $servers.Count, $checks.Count, $elapsed.TotalSeconds)
Add-Line "Full detail: ``$runDir`` (one CSV per check and server, e.g. ``Waits_<server>.csv``, plus RunLog.csv)."
Add-Line ''
# Availability groups seen in this run, keyed by the AG's group_id (the same GUID on every replica), so two unrelated AGs that
# happen to share a name are never merged. Membership comes from AG_Config, which every replica returns.
$agGroups = [ordered]@{}      # group_id -> labels of the servers in this run that host a replica
$agNames  = @{}               # group_id -> AG name
$agRole   = @{}               # label -> "AGName: PRIMARY"
if ($results.ContainsKey('AG_Config')) {
    foreach ($r in $results['AG_Config'].ToArray()) {
        $gid = [string]$r.group_id
        if (-not $gid) { continue }
        $agNames[$gid] = [string]$r.name
        if (-not $agGroups.Contains($gid)) { $agGroups[$gid] = New-Object System.Collections.Generic.List[string] }
        if (-not $agGroups[$gid].Contains([string]$r.ServerLabel)) { $agGroups[$gid].Add([string]$r.ServerLabel) }
    }
}
if ($results.ContainsKey('AG_Replicas')) {
    foreach ($r in $results['AG_Replicas'].ToArray()) {
        if ($r.is_local -eq $true) {
            $lbl2 = [string]$r.ServerLabel
            $agRole[$lbl2] = (@($agRole[$lbl2]) + ("{0}: {1}" -f $r.AGName, $r.role_desc) | Where-Object { $_ }) -join '; '
        }
    }
}

Add-Line '## Servers'
Add-Line ''
Add-Line '| Host | SQL Server | Version | Edition | Sysadmin | AG role | OK | Problems | Note |'
Add-Line '|---|---|---|---|---|---|---|---|---|'
foreach ($i in $serverInfo) {
    $mine = @($log | Where-Object { $_.Server -eq $i.Host })
    $ok   = @($mine | Where-Object { $_.Status -eq 'OK' }).Count
    $bad  = @($mine | Where-Object { Test-Problem $_ }).Count
    $role = if ($agRole.ContainsKey($i.Label)) { $agRole[$i.Label] } else { '' }
    Add-Line ("| {0} | {1} | {2} | {3} | {4} | {5} | {6} | {7} | {8} |" -f (Format-Cell $i.Host), (Format-Cell $i.ServerName), (Format-Cell $i.Version), (Format-Cell $i.Edition 28), $i.Sysadmin, (Format-Cell $role 40), $ok, $bad, (Format-Cell $i.Note 70))
}
# ---- availability group alerts: the things worth reading first
function Get-Rows([string]$check) { if ($results.ContainsKey($check)) { $results[$check].ToArray() } else { @() } }
$alerts = New-Object System.Collections.Generic.List[string]
try {
foreach ($r in (Get-Rows 'AG_Database_Health')) {
    $who = "{0} / {1} on {2}" -f $r.AGName, $r.DatabaseName, $r.ReplicaServerName
    if ($r.synchronization_health_desc -and $r.synchronization_health_desc -ne 'HEALTHY') {
        $alerts.Add(("**{0}**: {1} ({2}){3}" -f $who, $r.synchronization_health_desc, $r.synchronization_state_desc, $(if ($r.is_suspended -eq $true) { ', data movement suspended: ' + $r.suspend_reason_desc } else { '' })))
    } elseif ($r.is_suspended -eq $true) {
        $alerts.Add(("**{0}**: data movement suspended ({1})" -f $who, $r.suspend_reason_desc))
    }
    if ($null -ne $r.secondary_lag_seconds -and [double]$r.secondary_lag_seconds -gt 60) { $alerts.Add(("**{0}**: secondary lag {1:N0} s" -f $who, [double]$r.secondary_lag_seconds)) }
    if ($null -ne $r.log_send_queue_size -and [double]$r.log_send_queue_size -gt 102400) { $alerts.Add(("**{0}**: log send queue {1:N0} KB" -f $who, [double]$r.log_send_queue_size)) }
    if ($null -ne $r.redo_queue_size -and [double]$r.redo_queue_size -gt 102400) { $alerts.Add(("**{0}**: redo queue {1:N0} KB" -f $who, [double]$r.redo_queue_size)) }
}
foreach ($r in (Get-Rows 'AG_Replicas')) {
    # every row counts, not just the local one: the primary reports the state of its secondaries (empty fields are skipped below)
    $who = "{0} replica {1} (seen from {2})" -f $r.AGName, $r.ReplicaServerName, $r.ServerName
    if ($r.operational_state_desc -and $r.operational_state_desc -ne 'ONLINE') { $alerts.Add(("**{0}**: operational state {1}" -f $who, $r.operational_state_desc)) }
    if ($r.connected_state_desc -and $r.connected_state_desc -ne 'CONNECTED') {
        $alerts.Add(("**{0}**: {1}{2}" -f $who, $r.connected_state_desc, $(if ($r.last_connect_error_number) { ' - last connect error ' + $r.last_connect_error_number + ': ' + (Format-Cell $r.last_connect_error_description 120) } else { '' })))
    }
    if ($r.synchronization_health_desc -and $r.synchronization_health_desc -ne 'HEALTHY') { $alerts.Add(("**{0}**: synchronization health {1}" -f $who, $r.synchronization_health_desc)) }
}
foreach ($r in (Get-Rows 'AG_Cluster')) {
    if ($r.Section -eq 'Cluster' -and $r.State -and $r.State -ne 'NORMAL_QUORUM') { $alerts.Add(("**cluster {0}** (seen from {1}): quorum state {2}" -f $r.ItemName, $r.ServerName, $r.State)) }
    if ($r.Section -eq 'Member' -and $r.State -and $r.State -ne 'UP') { $alerts.Add(("**cluster member {0}** (seen from {1}): {2}" -f $r.ItemName, $r.ServerName, $r.State)) }
}
foreach ($r in (Get-Rows 'AG_Endpoint')) {
    if ($r.state_desc -and $r.state_desc -ne 'STARTED') { $alerts.Add(("**AG endpoint on {0}**: {1}" -f $r.ServerName, $r.state_desc)) }
    if ($null -ne $r.DaysToCertificateExpiry -and "$($r.DaysToCertificateExpiry)" -ne '' -and [int]$r.DaysToCertificateExpiry -lt 60) { $alerts.Add(("**AG endpoint certificate on {0}**: expires in {1} day(s)" -f $r.ServerName, $r.DaysToCertificateExpiry)) }
}
foreach ($r in (Get-Rows 'AG_Config')) {
    if ($r.synchronization_health_desc -and $r.synchronization_health_desc -ne 'HEALTHY') { $alerts.Add(("**{0}** (seen from {1}): group synchronization health {2}" -f $r.name, $r.ServerName, $r.synchronization_health_desc)) }
}
foreach ($r in (Get-Rows 'AG_Backups')) {
    if ($r.IsPreferredBackupReplicaHere -eq 1 -or "$($r.IsPreferredBackupReplicaHere)" -eq '1') {
        # on a secondary the full backups must be COPY_ONLY, so count either kind
        $full = @($r.LastFullBackup, $r.LastCopyOnlyFull | Where-Object { $_ } | ForEach-Object { [datetime]$_ } | Sort-Object -Descending) | Select-Object -First 1
        if (-not $full -or $full -lt (Get-Date).AddDays(-7)) {
            $alerts.Add(("**{0} / {1} on {2}**: preferred backup replica, but no full backup (including copy-only) in its own msdb history {3}. Backup history is per server: after a failover or a preference change the new preferred replica has none, so check where backups really run." -f $r.AGName, $r.DatabaseName, $r.ServerName, $(if ($full) { 'since ' + (Format-Cell $full) } else { 'at all' })))
        }
    }
}
} catch {
    Write-Warning ("AG alert logic failed (summary continues without it): " + $_.Exception.Message + ' | ' + ($_.ScriptStackTrace -replace "`r?`n", ' // ') + ' | ' + $_.Exception.GetType().FullName)
    $alerts.Add('(the alert logic itself failed - read the AG tables below)')
}
# An AG check that could not run or was only partly collected is NOT "healthy": report it as unchecked
$agNotRun  = @($log | Where-Object { $_.Check -like 'AG_*' -and $_.Status -eq 'ERROR' })      # no data at all
$agPartial = @($log | Where-Object { $_.Check -like 'AG_*' -and $_.Status -eq 'PARTIAL' })    # data returned, but incomplete
if ($agGroups.Count -gt 0 -or $agNotRun.Count -gt 0) {
    Add-Line ''
    Add-Line '## Availability group alerts'
    Add-Line ''
    foreach ($a in ($alerts | Select-Object -Unique)) { Add-Line ("- " + $a) }
    foreach ($g in ($agNotRun | Group-Object Server)) {
        $first = ($g.Group | Where-Object { $_.Message } | Select-Object -First 1).Message
        Add-Line ("- **NOT CHECKED on {0}**: {1} AG check(s) returned nothing ({2}). First message: {3}" -f $g.Name, $g.Count, (($g.Group | ForEach-Object { $_.Check -replace '^AG_', '' }) -join ', '), (Format-Cell $first 220))
    }
    foreach ($p in $agPartial) { Add-Line ("- *Incomplete* {0} on {1}: {2}" -f ($p.Check -replace '^AG_', ''), $p.Server, (Format-Cell $p.Message 260)) }
    if ($agNotRun.Count -gt 0) {
        Add-Line ''
        Add-Line ($(if ($alerts.Count -eq 0) { 'No problem was found in the AG data that was collected, but ' } else { '' }) + 'the AG checks listed as NOT CHECKED returned nothing, so this is not a clean bill of health.')
    } elseif ($alerts.Count -eq 0) {
        Add-Line ('None: every AG database is synchronized and healthy, replicas are connected, quorum is normal, endpoints are started.' + $(if ($agPartial.Count -gt 0) { ' (Some checks were incomplete: see the lines above.)' } else { '' }))
    }
}

Add-Line ''
Add-Line '## Check results (rows returned; * = partial, skip, ERR)'
Add-Line ''
$hdr = '| Check | ' + (($serverInfo | ForEach-Object { Format-Cell $_.Label 18 }) -join ' | ') + ' |'
Add-Line $hdr
Add-Line ('|---|' + (($serverInfo | ForEach-Object { '---:' }) -join '|') + '|')
foreach ($ck in $checks) {
    $cells = foreach ($i in $serverInfo) {
        $e = $log | Where-Object { $_.Server -eq $i.Host -and $_.Check -eq $ck.Name } | Select-Object -First 1
        if (-not $e) { '' }
        else {
            switch ($e.Status) {
                'OK'      { [string]$e.Rows }
                'PARTIAL' { "$($e.Rows)*" }
                'SKIPPED' { 'skip' }
                default   { 'ERR' }
            }
        }
    }
    Add-Line ("| {0} | {1} |" -f $ck.Name, ($cells -join ' | '))
}

$notMI    = @($log | Where-Object { $_.Status -eq 'SKIPPED' -and ([string]$_.Message).StartsWith('Not applicable on Azure SQL Managed Instance') })
$problems = @($log | Where-Object { ($_.Status -ne 'OK' -or $_.Message) -and $notMI -notcontains $_ })
if ($notMI.Count) {
    Add-Line ''
    Add-Line '## Not applicable on Azure SQL Managed Instance'
    Add-Line ''
    foreach ($g in ($notMI | Group-Object Server)) { Add-Line ("- **{0}** - {1} checks skipped because Azure runs that part of the server: {2}" -f $g.Name, $g.Count, (($g.Group | ForEach-Object { $_.Check }) -join ', ')) }
}
Add-Line ''
Add-Line '## Errors, skips and warnings'
Add-Line ''
if ($problems.Count -eq 0) { Add-Line 'None.' }
else {
    # a connection failure hits every check the same way: report it once per server
    foreach ($p in ($problems | Where-Object { $_.Message -notlike 'connect failed*' })) {
        Add-Line ("- **{0} / {1}** - {2}: {3}" -f $p.Server, $p.Check, $p.Status, (Format-Cell $p.Message 260))
    }
    foreach ($g in ($problems | Where-Object { $_.Message -like 'connect failed*' } | Group-Object Server)) {
        Add-Line ("- **{0}** - could not connect, none of the {1} checks ran: {2}" -f $g.Name, $g.Count, (Format-Cell $g.Group[0].Message 260))
    }
}

# ---- drift between replicas of the same availability group
$driftChecks = @($checks | Where-Object { $_.Meta.DriftKey })
if ($agGroups.Count -gt 0 -and $driftChecks.Count -gt 0) {
    Add-Line ''
    Add-Line '## Drift between replicas of the same availability group'
    Add-Line ''
    Add-Line 'Compares what the AG does not replicate (settings, logins, Agent jobs, linked servers, trace flags, database options). Only servers in this run are compared.'
    foreach ($ag in $agGroups.Keys) {
        $labels = @($agGroups[$ag])
        Add-Line ''
        Add-Line ("### {0}  ({1})" -f $agNames[$ag], ($labels -join ', '))
        if ($labels.Count -lt 2) { Add-Line ''; Add-Line 'Only one replica was in this run, so nothing to compare.'; continue }
        foreach ($ck in $driftChecks) {
            $okLabels = @($labels | Where-Object {
                $lb = $_
                $e = $log | Where-Object { $_.Label -eq $lb -and $_.Check -eq $ck.Name } | Select-Object -First 1
                $e -and $e.Status -eq 'OK'      # a PARTIAL collection would show false "missing on" differences
            })
            $notCollected = @($labels | Where-Object { $okLabels -notcontains $_ })
            $diffs = New-Object System.Collections.Generic.List[string]
            if ($okLabels.Count -ge 2 -and $results.ContainsKey($ck.Name)) {
                $per = @{}
                foreach ($lb in $okLabels) {
                    $d = @{}
                    foreach ($row in @($results[$ck.Name] | Where-Object { $_.ServerLabel -eq $lb })) {
                        $sig = (@($ck.Meta.DriftCompare | ForEach-Object { Format-Cell $row.$_ 400 }) -join ' | ')
                        $d[[string]$row.($ck.Meta.DriftKey)] = $sig
                    }
                    $per[$lb] = $d
                }
                $allKeys = @($per.Values | ForEach-Object { $_.Keys } | Sort-Object -Unique)
                foreach ($k in $allKeys) {
                    $missing = @($okLabels | Where-Object { -not $per[$_].ContainsKey($k) })
                    if ($missing.Count -gt 0) {
                        $diffs.Add(("``{0}`` is missing on {1}" -f $k, ($missing -join ', ')))
                    } else {
                        $vals = @($okLabels | ForEach-Object { $per[$_][$k] } | Sort-Object -Unique -CaseSensitive)
                        if ($vals.Count -gt 1) {
                            $detail = ($okLabels | ForEach-Object { "{0}=[{1}]" -f $_, $per[$_][$k] }) -join '; '
                            $diffs.Add(("``{0}`` differs: {1}" -f $k, $detail))
                        }
                    }
                }
            }
            $head = "- **{0}**: " -f $ck.Name
            if ($notCollected.Count -gt 0) { $head += "(not collected from {0}) " -f ($notCollected -join ', ') }
            if ($okLabels.Count -lt 2) { Add-Line ($head + 'not enough servers collected to compare.') }
            elseif ($diffs.Count -eq 0) { Add-Line ($head + 'no differences.') }
            else {
                Add-Line ($head + ("{0} difference(s)" -f $diffs.Count))
                foreach ($x in ($diffs | Select-Object -First 15)) { Add-Line ("  - " + (Format-Cell $x 400)) }
                if ($diffs.Count -gt 15) { Add-Line ("  - ... {0} more (compare the CSVs)" -f ($diffs.Count - 15)) }
            }
        }
    }
}

if (@($problems | Where-Object { $_.Message -match 'permission was denied|VIEW SERVER STATE|VIEW DATABASE STATE|Login failed' }).Count -gt 0) {
    Add-Line ''
    Add-Line '### Permissions the audit login needs'
    Add-Line ''
    Add-Line '- Instance-wide DMVs (waits, memory, query stats, AG state): `GRANT VIEW SERVER STATE` (on 2022+ `VIEW SERVER PERFORMANCE STATE` / `VIEW SERVER SECURITY STATE`).'
    Add-Line '- Object names and definitions in every database: `GRANT VIEW ANY DEFINITION`, and a user in each database (or `CONNECT ANY DATABASE`).'
    Add-Line '- Agent jobs, schedules, operators and backup history live in msdb: add the login to the msdb role `SQLAgentReaderRole` and `db_datareader`.'
    Add-Line '- SQL error log: `GRANT EXECUTE ON sys.xp_readerrorlog` and `sys.xp_enumerrorlogs` in master. Without them the EventLog and Backups_IO_Frozen checks cannot run.'
    Add-Line '- The simplest route for an audit is a temporary sysadmin login; everything above is the least-privilege alternative.'
}

$headline = @($checks | Where-Object { ($SummaryRows -ge 0 -and $SummaryRows -gt 0) -or ($SummaryRows -lt 0 -and $_.Meta.SummaryRows -gt 0) })
if ($headline.Count -gt 0) {
    Add-Line ''
    Add-Line '## Headline checks'
    foreach ($ck in $headline) {
        if (-not $results.ContainsKey($ck.Name) -or $results[$ck.Name].Count -eq 0) { continue }
        $n = if ($SummaryRows -gt 0) { $SummaryRows } else { $ck.Meta.SummaryRows }
        $all = $results[$ck.Name]
        $props = @($all[0].PSObject.Properties.Name | Where-Object { $_ -notin @('ServerLabel', 'CaptureDate', 'CaptureDate_10') } | Select-Object -First 9)
        Add-Line ''
        Add-Line "### $($ck.Name)"
        Add-Line ''
        Add-Line ('| Server | ' + (($props | ForEach-Object { $_ }) -join ' | ') + ' |')
        Add-Line ('|---|' + (($props | ForEach-Object { '---' }) -join '|') + '|')
        foreach ($i in $serverInfo) {
            $mine = @($all | Where-Object { $_.ServerLabel -eq $i.Label } | Select-Object -First $n)
            foreach ($row in $mine) {
                $cells = foreach ($p in $props) { Format-Cell $row.$p }
                Add-Line ("| {0} | {1} |" -f (Format-Cell $i.Label 18), ($cells -join ' | '))
            }
        }
    }
}

[IO.File]::WriteAllText($summaryPath, $sb.ToString(), (New-Object System.Text.UTF8Encoding($false)))
}

$summaryPath = Join-Path $runDir 'Summary.md'
Write-AuditSummary $serverInfo $log $results $servers $summaryPath
if ($servers.Count -gt 1) {
    foreach ($srv1 in $servers) {
        $si1 = @($serverInfo | Where-Object { $_.Host -eq $srv1.Host })
        $lg1 = @($log | Where-Object { $_.Server -eq $srv1.Host })
        $rs1 = @{}
        foreach ($k in $results.Keys) {
            $one = New-Object System.Collections.Generic.List[object]
            $one.AddRange([object[]]@($results[$k].ToArray() | Where-Object { $_.ServerLabel -eq $srv1.Label }))
            $rs1[$k] = $one
        }
        Write-AuditSummary $si1 $lg1 $rs1 @($srv1) (Join-Path $runDir ('Summary_{0}.md' -f (Get-SafeName $srv1.Label)))
    }
}

Write-Host ''
Write-Host ''
Write-Host 'Servers:' -ForegroundColor Cyan
foreach ($i in $serverInfo) {
    $mine = @($log | Where-Object { $_.Server -eq $i.Host }); $okc = @($mine | Where-Object { $_.Status -eq 'OK' }).Count; $bad = @($mine | Where-Object { Test-Problem $_ }).Count
    Write-Host ("  {0,-18} {1,-8} {2} OK, {3} with problems{4}" -f $i.Host, $(if ($i.Version) { 'reached' } else { 'FAILED' }), $okc, $bad, $(if ($i.Note) { '  (' + $i.Note.Substring(0, [Math]::Min(80, $i.Note.Length)) + ')' } else { '' })) -ForegroundColor $(if ($i.Version) { 'Gray' } else { 'Red' })
}
Write-Host "Done in $([math]::Round($elapsed.TotalSeconds)) s." -ForegroundColor Green
Write-Host "Summary : $summaryPath"
Write-Host "Folder  : $runDir"

# ---------------------------------------------------------------- -SummaryReport: the one-page summary for the person who ran the audit (reads the CSV files, touches no server)
if ($SummaryReport) {
    $sumTool = Join-Path $scriptDir 'Tools\New-AuditSummary.ps1'
    try {
        if (-not (Test-Path -LiteralPath $sumTool)) { throw "Tools\New-AuditSummary.ps1 is missing from this folder." }
        if ($NoOpen) { & $sumTool -RunFolder $runDir } else { & $sumTool -RunFolder $runDir -Open }
    } catch {
        Write-Host "The summary page could not be written: $($_.Exception.Message)" -ForegroundColor Yellow
        Write-Host 'The audit itself finished; the result files are in the folder above.' -ForegroundColor Yellow
    }
}

# ---------------------------------------------------------------- -GenerateFixes: write the index fix SCRIPT FILES (nothing is run, on any server)
if ($GenerateFixes) {
    $tool = Join-Path $scriptDir 'Tools\New-IndexFixScripts.py'
    $py = $null
    foreach ($cand in 'python', 'py') { $c = Get-Command $cand -ErrorAction SilentlyContinue | Select-Object -First 1; if ($c) { $py = $c.Source; break } }
    Write-Host ''
    foreach ($i in $serverInfo) {
        if (-not $i.Version) { continue }
        $label = if ($i.Label) { $i.Label } else { $i.Host }
        if ($py -and (Test-Path -LiteralPath $tool)) {
            Write-Host "== GenerateFixes: $($i.Host) (script files only, nothing is run) ==" -ForegroundColor Cyan
            & $py $tool $runDir --server $label
        } else {
            Write-Host "GenerateFixes: Python was not found here. Copy this run folder to a PC with Python and run:" -ForegroundColor Yellow
            Write-Host "  python Tools\New-IndexFixScripts.py `"$runDir`" --server $label"
        }
    }
}
