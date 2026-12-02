<#
  New-AuditSummary.ps1 - one-page summary of an audit run, built on your own PC (Windows PowerShell 5.1, no Python).

      .\New-AuditSummary.ps1 -RunFolder <Output\date_time> [-RunFolder <more>] [-Customer "Name"] [-Out Summary.html] [-Open]

  Shows how many problems the audit found with backups, settings and security, availability groups, and space and speed, how
  serious each is, and what happens if it is left. Nothing is sent anywhere and nothing is changed on any server:
  it only reads the CSV files the audit wrote.

  Each finding shows its priority, area and title; the evidence is in the CSV files. One run folder per server is read as it is.
#>
[CmdletBinding(PositionalBinding = $false)]
param(
    [Parameter(Mandatory, Position = 0)][string[]]$RunFolder,
    [string]$Customer = '',
    [string]$Out = '',
    [string]$PreparedBy = '',
    [switch]$Open,
    [Parameter(ValueFromRemainingArguments)][string[]]$MoreFolders       # further run folders written without a comma
)
$ErrorActionPreference = 'Stop'
$inv = [Globalization.CultureInfo]::InvariantCulture
$ToolDir = Split-Path -Parent $MyInvocation.MyCommand.Path

# ------------------------------------------------------------------------------------------------------------ small helpers
function Esc([string]$s) { [Net.WebUtility]::HtmlEncode($s) }
function Txt($v) { if ($null -eq $v) { '' } else { [string]$v } }
function Num($x) {
    if ($null -eq $x) { return $null }
    $s = ([string]$x).Replace(',', '').Trim()
    if ($s -eq '' -or $s -eq 'NULL') { return $null }
    $d = 0.0
    if ([double]::TryParse($s, [Globalization.NumberStyles]::Float, $inv, [ref]$d)) { return $d }
    return $null
}
function N0($x) { if ($null -eq $x) { 0.0 } else { [double]$x } }                     # a missing number counts as 0
function OrD($x, $d) { if ($null -eq $x -or $x -eq 0) { $d } else { $x } }              # the default when missing or 0
function F0($x) { ([double]$x).ToString('F0', $inv) }
function F1($x) { ([double]$x).ToString('F1', $inv) }
function C0($x) { ([double]$x).ToString('N0', $inv) }
function C1($x) { ([double]$x).ToString('N1', $inv) }
function Truthy($x) { (Txt $x).Trim().ToLower() -in @('1', 'true', 'yes') }
function InSet($v, [string[]]$set) { (Txt $v) -in $set }
function Starts($s, [string]$p) { (Txt $s).StartsWith($p, [StringComparison]::Ordinal) }
function Rx([string]$s, [string]$p) { [regex]::IsMatch($s, $p) }
function RxI([string]$s, [string]$p) { [regex]::IsMatch($s, $p, 'IgnoreCase') }
function Get-Safe([string]$s) { $t = ([regex]::Replace($s, '[\\/:*?"<>|\s]+', '_')).Trim('_'); if ($t.Length -gt 60) { $t.Substring(0, 60) } else { $t } }
function Pct([double]$a, [double]$b) {                                                  # 'a (p%)'
    if (-not $b) { return (C0 $a).Replace(',', '') }
    $p = 100 * $a / $b
    $pt = if ($p -gt 0 -and $p -lt 1) { '<1' } else { F0 $p }
    return ('{0} ({1}%)' -f ([int]$a), $pt)
}
function Fmt-GB($mb) { if ($null -eq $mb) { return '' }; $g = $mb / 1024.0; if ($g -ge 10) { (C0 $g) + ' GB' } else { (C1 $g) + ' GB' } }
function Parse-Dt($s) {
    $s = (Txt $s).Trim()
    $r = [datetime]::MinValue
    $fmts = [string[]]@('M/d/yyyy h:mm:ss tt', 'yyyy-MM-dd HH:mm:ss', 'yyyy-MM-dd HH:mm', 'M/d/yyyy H:mm:ss', 'yyyy-MM-dd')
    if ([datetime]::TryParseExact($s, $fmts, $inv, [Globalization.DateTimeStyles]::None, [ref]$r)) { return $r }
    return $null
}
function Sort-Ord([string[]]$a) { $l = New-Object 'System.Collections.Generic.List[string]'; foreach ($x in $a) { $l.Add($x) }; $l.Sort([StringComparer]::Ordinal); return , $l.ToArray() }
function Uniq-Ord($vals) { $h = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal); foreach ($v in $vals) { [void]$h.Add((Txt $v)) }; return , $h }

# ------------------------------------------------------------------------------------------------------------ reading a run
$Renames = @{ Blitz = 'Server_Health_Check'; Blitz_Deep = 'Server_Health_Deep'; Blitz_Index = 'Index_Health_Check'; Blitz_Cache = 'Query_Cache_Check'; Blitz_Backups = 'Backup_Risk_Check'; Blitz_Lock = 'Deadlock_Check' }
$Legacy = @{}; foreach ($k in $Renames.Keys) { $Legacy[$Renames[$k]] = $k }

function Read-Csv([string]$path) {
    if (-not (Test-Path -LiteralPath $path)) { return @() }
    $rows = @(Import-Csv -LiteralPath $path -Encoding UTF8)
    foreach ($r in $rows) {                                  # the runner prefixes a cell starting with = + - @ with ' so Excel will not run it; undo that
        foreach ($p in $r.PSObject.Properties) {
            $v = $p.Value
            if ($v -is [string] -and $v.Length -gt 1 -and $v[0] -eq "'" -and "=+-@`t`r".Contains([string]$v[1])) { $p.Value = $v.Substring(1) }
        }
    }
    return $rows
}

function New-Run([string]$folder, [string]$server) {
    $run = [pscustomobject]@{ Folder = $folder; Server = $server; Log = @(); Cache = @{}; IsMI = $false }
    $log = @(Read-Csv (Join-Path $folder 'RunLog.csv') | Where-Object { $_.Server -eq $server -or $_.Label -eq $server })
    foreach ($l in $log) { if ($Renames.ContainsKey($l.Check)) { $l.Check = $Renames[$l.Check] } }
    $run.Log = $log
    # Azure SQL Managed Instance: the runner skips the checks that do not apply there with this message prefix
    $run.IsMI = [bool]@($log | Where-Object { ([string]$_.Message).StartsWith('Not applicable on Azure SQL Managed Instance') }).Count
    return $run
}
function Rows($run, [string]$check) {
    if ($run.Cache.ContainsKey($check)) { return $run.Cache[$check] }
    $res = @()
    foreach ($name in @($check, $Legacy[$check])) {
        if (-not $name) { continue }
        $f = Join-Path $run.Folder ('{0}_{1}.csv' -f $name, (Get-Safe $run.Server))
        if (Test-Path -LiteralPath $f) { $res = @(Read-Csv $f); break }
    }
    $run.Cache[$check] = $res
    return $res
}
function Status($run, [string]$check) { $run.Log | Where-Object { $_.Check -eq $check } | Select-Object -First 1 }
function Is-Unreachable($run) {
    $l = @($run.Log)
    return ($l.Count -gt 0 -and @($l | Where-Object { $_.Status -ne 'ERROR' -or -not (Starts $_.Message 'connect failed') }).Count -eq 0)
}
function Get-Servers([string]$folder) {
    $seen = New-Object 'System.Collections.Generic.List[string]'
    foreach ($r in (Read-Csv (Join-Path $folder 'RunLog.csv'))) {
        $s = if (Txt $r.Label) { $r.Label } else { $r.Server }
        if ($s -and -not $seen.Contains($s)) { $seen.Add($s) }
    }
    return , $seen.ToArray()
}
function Load-Runs([string[]]$folders) {
    $hist = [ordered]@{}
    foreach ($f in $folders) { foreach ($s in (Get-Servers $f)) { $k = $s.ToLower(); if (-not $hist.Contains($k)) { $hist[$k] = @() }; $hist[$k] += , @($f, $s) } }
    $runs = @()
    foreach ($k in ($hist.Keys | Sort-Object)) {
        $lst = @($hist[$k] | Sort-Object { Split-Path -Leaf $_[0] } -Descending)      # newest first
        $pick = $lst[0]
        foreach ($c in $lst) {
            $rl = @(Read-Csv (Join-Path $c[0] 'RunLog.csv') | Where-Object { $_.Server -eq $c[1] -or $_.Label -eq $c[1] })
            if (@($rl | Where-Object { $_.Status -in 'OK', 'PARTIAL' }).Count) { $pick = $c; break }
        }
        $runs += , (New-Run $pick[0] $pick[1])
    }
    return $runs
}

# Backups of a database that belongs to an availability group are often taken on another replica; a newer backup recorded on another audited server counts.
$PeerBackups = @{}
function Build-PeerBackups($runs) {
    $PeerBackups.Clear()
    foreach ($run in $runs) {
        $agDbs = Uniq-Ord (Rows $run 'AG_Backups' | ForEach-Object { $_.DatabaseName } | Where-Object { $_ })
        if (-not $agDbs.Count) { continue }
        $mine = @{}
        foreach ($other in $runs) {
            if ($other -eq $run -or (Is-Unreachable $other)) { continue }
            foreach ($r in (Rows $other 'Backup_Details')) {
                $db = Txt $r.database_name
                if (-not $agDbs.Contains($db)) { continue }
                $t = Parse-Dt $r.backup_start_date; $typ = Txt $r.backup_type
                if (-not $t) { continue }
                if (-not $mine.ContainsKey($db)) { $mine[$db] = @{} }
                if (-not $mine[$db].ContainsKey($typ) -or $t -gt $mine[$db][$typ]) { $mine[$db][$typ] = $t }
            }
        }
        $PeerBackups[$run.Server] = $mine
    }
}

# ------------------------------------------------------------------------------------------------------------ SQL Server build support dates
$Versions = @{}
$vf = Join-Path $ToolDir 'SqlServerVersions.sql'
if (Test-Path -LiteralPath $vf) {
    $pat = "\(\s*(\d+),\s*(\d+),\s*'([^']*)',\s*'[^']*',\s*'(\d{4}-\d\d-\d\d)',\s*'(\d{4}-\d\d-\d\d)',\s*'(\d{4}-\d\d-\d\d)',\s*'([^']*)',\s*'([^']*)'\)"
    foreach ($m in [regex]::Matches([IO.File]::ReadAllText($vf), $pat)) {
        $g = $m.Groups; $mj = [int]$g[1].Value
        if (-not $Versions.ContainsKey($mj)) { $Versions[$mj] = @() }
        $Versions[$mj] += , [pscustomobject]@{ Minor = [int]$g[2].Value; Released = [datetime]::ParseExact($g[4].Value, 'yyyy-MM-dd', $inv); Mainstream = [datetime]::ParseExact($g[5].Value, 'yyyy-MM-dd', $inv); Extended = [datetime]::ParseExact($g[6].Value, 'yyyy-MM-dd', $inv); Name = $g[7].Value; Level = $g[8].Value }
    }
}
function Build-Status([string]$ver) {
    $p = $ver.Split('.')
    if ($p.Count -lt 3) { return $null }
    $major = 0; $build = 0
    if (-not ([int]::TryParse($p[0], [ref]$major) -and [int]::TryParse($p[2], [ref]$build))) { return $null }
    $rows = @($Versions[$major]); if (-not $rows.Count -or $null -eq $rows[0]) { return $null }
    $below = @($rows | Where-Object { $_.Minor -le $build })
    $cur = if ($below.Count) { $below | Sort-Object Minor | Select-Object -Last 1 } else { $rows | Sort-Object Minor | Select-Object -First 1 }
    $latest = $rows | Sort-Object Minor | Select-Object -Last 1
    $today = (Get-Date).Date
    return [pscustomobject]@{ Cur = $cur; Latest = $latest; MonthsBehind = [math]::Max(0, [math]::Floor(($latest.Released - $cur.Released).Days / 30)); OutOfSupport = ($cur.Extended -lt $today); MainstreamOver = ($cur.Mainstream -lt $today) }
}

# ------------------------------------------------------------------------------------------------------------ the findings (priority, area, title)
# 1 = urgent, 2 = plan it, 3 = good to know.
$BlitzMap = @(
    @('^Memory Dumps Have Occurred', 2, 'Reliability', 'SQL Server has written memory dumps'),
    @('^Server restarted in last 24 hours', 3, 'Reliability', 'SQL Server restarted within a day of the review'),
    @('^User Databases on C Drive', 3, 'Storage', '{n} user database(s) sit on the C drive'),
    @('^Shrink Database (Job|Step)', 3, 'Maintenance', 'A job or maintenance plan shrinks databases'),
    @('^Auto-(Create|Update) Stats Disabled', 3, 'Performance', 'Automatic statistics are off in {n} database(s)'),
    @('^Recovery Interval Not Optimal', 3, 'Configuration', 'Recovery interval is not at the recommended value in {n} database(s)'),
    @('^Transaction Log Larger than Data File', 3, 'Capacity', '{n} database(s) have a transaction log larger than the data'),
    @('^(Many Plans for One Query|High Number of Cached Plans)', 3, 'Performance', 'The plan cache is bloated by near-identical queries'),
    @('^MSDB Backup History Not Purged', 3, 'Housekeeping', 'Old backup history is never cleaned out of msdb'),
    @('^Agent Jobs Starting Simultaneously', 3, 'Jobs', 'Several scheduled jobs are set to start at the same moment'),
    @('^Snapshotting Too Many Databases', 3, 'Design', 'Too many database snapshots exist'),
    @('^Implicit Transactions', 3, 'Design', 'Connections are using implicit transactions'),
    @('^Repetitive Steps In Maintenance Plans', 3, 'Maintenance', 'Maintenance plans repeat the same step')
)

function Get-Findings($run) {
    $script:fs = New-Object System.Collections.Generic.List[object]
    function Add-F([int]$prio, [string]$area, [string]$title) { $script:fs.Add([pscustomobject]@{ prio = $prio; area = $area; title = $title; idx = $script:fs.Count }) }
    function SecOk([string]$c) { $s = Status $run $c; return ($null -ne $s -and $s.Status -in 'OK', 'PARTIAL') }
    $LQ = [string][char]0x201C; $RQ = [string][char]0x201D

    $adv = @(Rows $run 'Instance_Info_Advanced')[0]; $cpu = @(Rows $run 'Instance_Info_CPU')[0]; $mem = @(Rows $run 'Memory_Snapshot1')[0]
    if (-not $adv) { $adv = [pscustomobject]@{} }; if (-not $cpu) { $cpu = [pscustomobject]@{} }; if (-not $mem) { $mem = [pscustomobject]@{} }
    $captured = Parse-Dt $mem.CaptureDate_10; if (-not $captured) { $captured = Parse-Dt $adv.CaptureDate }
    $start = Parse-Dt $cpu.'SQL Server Start Time'
    $ref = if ($captured) { $captured } else { Get-Date }
    $uptimeDays = if ($start) { ($ref - $start).TotalSeconds / 86400.0 } else { $null }

    # --- disks
    foreach ($d in (Rows $run 'OS_Disk_Space')) {
        $p = Num $d.PctFreeExact; if ($null -eq $p) { continue }
        if ($p -lt 10) { Add-F 1 'Capacity' ("Drive $($d.Drive) is nearly full ($(F1 $p)% free)") }
        elseif ($p -lt 20) { Add-F 2 'Capacity' ("Drive $($d.Drive) is getting full ($(F1 $p)% free)") }
    }

    # --- databases
    $last = @{}
    foreach ($r in (Rows $run 'Backup_Details')) {
        $t = Parse-Dt $r.backup_start_date; $typ = Txt $r.backup_type; $n = Txt $r.database_name
        if (-not $last.ContainsKey($n)) { $last[$n] = @{} }
        if ($t -and (-not $last[$n].ContainsKey($typ) -or $t -gt $last[$n][$typ])) { $last[$n][$typ] = $t }
    }
    if ($PeerBackups.ContainsKey($run.Server)) {
        foreach ($db in $PeerBackups[$run.Server].Keys) {
            if (-not $last.ContainsKey($db)) { $last[$db] = @{} }
            foreach ($typ in $PeerBackups[$run.Server][$db].Keys) { $t = $PeerBackups[$run.Server][$db][$typ]; if (-not $last[$db].ContainsKey($typ) -or $t -gt $last[$db][$typ]) { $last[$db][$typ] = $t } }
        }
    }
    $recmodel = @{}; foreach ($r in (Rows $run 'Instance_Info_Recovery_Model')) { $recmodel[(Txt $r.DatabaseName)] = Txt $r.RecoveryModelDesc }
    $dbs = @()
    foreach ($r in (Rows $run 'DB_File_Details')) {
        $n = Txt $r.'Database Name'; $lb = if ($last.ContainsKey($n)) { $last[$n] } else { @{} }
        $dbs += , [pscustomobject]@{ name = $n; data = Num $r.'Data Size (Mb)'; dfp = Num $r.'Data Free %'; log = Num $r.'Log Size (Mb)'; lfp = Num $r.'Log Free %'
                                     recovery = $recmodel[$n]; full = $lb['Database']; logbk = $lb['Log'] }
    }
    foreach ($d in $dbs) {
        if ($d.name -eq 'tempdb') { continue }
        # Managed Instance: Azure takes the backups and msdb does not record them, so no per-database backup findings
        if (-not $run.IsMI -and $d.recovery -eq 'FULL' -and (-not $d.logbk -or ($ref - $d.logbk).TotalSeconds -gt 86400)) { Add-F 1 'Backups' "$($d.name): FULL recovery but no log backup in 24 hours" }
        if (-not $run.IsMI -and (-not $d.full -or [math]::Floor(($ref - $d.full).TotalDays) -ge 7) -and $d.name -ne 'model') { Add-F 1 'Backups' "$($d.name): no full backup in the last 7 days" }
        if ($d.log -and $null -ne $d.lfp -and $d.log -gt 51200 -and $d.lfp -ge 95) { Add-F 2 'Capacity' "$($d.name): the transaction log is $(Fmt-GB $d.log) and almost empty" }
        if ($d.data -and $null -ne $d.dfp -and $d.dfp -le 2 -and $d.data -gt 102400) { Add-F 3 'Capacity' "$($d.name): data file is full ($(F0 $d.dfp)% free inside the $(Fmt-GB $d.data) file)" }
    }
    $tdb = $dbs | Where-Object { $_.name -eq 'tempdb' } | Select-Object -First 1
    if ($tdb -and $null -ne $tdb.lfp -and $tdb.lfp -lt 10) { Add-F 3 'Capacity' "tempdb log was $(F0 (100 - $tdb.lfp))% used when sampled" }

    # --- jobs
    $js = Rows $run 'Agent_Job_Success_Percent'
    $bad = @($js | Where-Object { (OrD (Num $_.'Success Rate (%)') 100) -lt 95 } | Sort-Object { Num $_.'Success Rate (%)' })
    $backupBad = @($bad | Where-Object { RxI (Txt $_.'Job Name') 'backup|bk\b' })
    foreach ($r in $backupBad) {
        $pc = Num $r.'Success Rate (%)'
        Add-F ($(if ((OrD $pc 100) -lt 80) { 1 } else { 2 })) 'Backups' ("Backup job $LQ$($r.'Job Name')$RQ fails often ($(F1 $pc)% success)")
    }
    $otherBad = @($bad | Where-Object { $backupBad -notcontains $_ })
    if ($otherBad.Count) { Add-F 2 'Jobs' "$($otherBad.Count) other Agent job(s) succeed less than 95% of the time" }
    $nn = @(Rows $run 'Agent_Job_No_Notifications'); $nonotify = @($nn | Where-Object { Starts $_.Notify_level 'No email' })
    if ($nonotify.Count) { Add-F 2 'Monitoring' "$($nonotify.Count) of $($nn.Count) enabled Agent jobs send no email at all" }

    # --- availability groups
    $reps = @(Rows $run 'AG_Replicas'); $dbh = @(Rows $run 'AG_Database_Health'); $clu = @(Rows $run 'AG_Cluster')
    foreach ($r in $dbh) {
        $who = "$($r.AGName) / $($r.DatabaseName) on $($r.ReplicaServerName)"
        if ((Txt $r.synchronization_health_desc) -and $r.synchronization_health_desc -ne 'HEALTHY') { Add-F 1 'Availability group' "${who}: $($r.synchronization_health_desc)" }
        foreach ($kl in @(@('log_send_queue_size', 'log send queue'), @('redo_queue_size', 'redo queue'))) {
            $v = Num $r.($kl[0]); if ($null -ne $v -and $v -gt 102400) { Add-F 2 'Availability group' ("${who}: large $($kl[1]) ($(C0 ($v / 1024)) MB)") }
        }
        $lag = Num $r.secondary_lag_seconds; if ($null -ne $lag -and $lag -gt 60) { Add-F 2 'Availability group' ("${who}: secondary lag $(C0 $lag) s") }
    }
    foreach ($r in $reps) { if ((Txt $r.connected_state_desc) -and $r.connected_state_desc -ne 'CONNECTED') { Add-F 1 'Availability group' "Replica $($r.ReplicaServerName) is $($r.connected_state_desc)" } }
    foreach ($r in $clu) {
        if ($r.Section -eq 'Cluster' -and $r.State -ne 'NORMAL_QUORUM') { Add-F 1 'Availability group' "Cluster quorum is $($r.State)" }
        if ($r.Section -eq 'Member' -and $r.State -ne 'UP') { Add-F 1 'Availability group' "Cluster node $($r.ItemName) is $($r.State)" }
    }
    $members = @($clu | Where-Object { $_.Section -eq 'Member' }); $cl = $clu | Where-Object { $_.Section -eq 'Cluster' } | Select-Object -First 1
    if ($cl -and $cl.ItemType -eq 'NODE_MAJORITY' -and $members.Count -and $members.Count % 2 -eq 0) { Add-F 2 'Availability group' "Cluster has $($members.Count) voting nodes and no witness" }
    if ($reps.Count -gt 1 -and -not @($reps | Where-Object { $_.failover_mode_desc -eq 'AUTOMATIC' }).Count) { Add-F 3 'Availability group' 'No replica is set to fail over automatically' }
    $ev = @(Rows $run 'EventLog')
    $drops = @($ev | Where-Object { (Txt $_.Text).Contains('connection timeout has occurred on a previously established connection') })
    if ($drops.Count) {
        $by = Uniq-Ord ($drops | ForEach-Object { $m = [regex]::Match((Txt $_.Text), "replica '([^']+)'"); if ($m.Success) { $m.Groups[1].Value } })
        Add-F 2 'Availability group' "Connections to $($by.Count) secondary replica(s) time out repeatedly ($($drops.Count) times in the log)"
    }
    $fhs = Status $run 'AG_Failover_History'
    if ($fhs -and (Starts $fhs.Message 'The AlwaysOn_health')) { Add-F 3 'Availability group' 'The AlwaysOn_health event session is not running' }

    # --- sp_Blitz findings
    $bl = @(Rows $run 'Server_Health_Check')
    foreach ($r in ($bl | Where-Object { $_.Finding -eq 'Log Backups to NUL' })) { Add-F 1 'Backups' "$($r.DatabaseName): log backups were sent to NUL" }
    foreach ($r in $bl) {
        if ($r.Finding -eq 'MSDB Backup History Not Purged') { Add-F 3 'Housekeeping' 'msdb keeps backup history for a very long time' }
        if ($r.Finding -eq 'No Alerts for Corruption') { Add-F 2 'Monitoring' 'No SQL Agent alerts for corruption (errors 823, 824, 825)' }
        if ($r.Finding -eq 'No Alerts for Sev 19-25') { Add-F 2 'Monitoring' 'No SQL Agent alerts for severity 19-25 errors' }
        if ($r.Finding -eq 'Many Plans for One Query') { Add-F 3 'Performance' 'One query has thousands of cached plans' }
    }
    if (@($bl | Where-Object { $_.Finding -eq 'System Database on C Drive' }).Count) { Add-F 3 'Housekeeping' 'System databases are on the C: drive' }

    # --- configuration and security
    $cfgv = @{}; foreach ($r in (Rows $run 'AG_Drift_Config')) { $cfgv[(Txt $r.SettingName)] = Txt $r.ValueInUse }
    $risky = @('Ole Automation Procedures', 'Ad Hoc Distributed Queries', 'clr enabled', 'xp_cmdshell', 'remote access') | Where-Object { $cfgv[$_] -eq '1' -and -not ($run.IsMI -and $_ -eq 'remote access') }   # remote access cannot be changed on a Managed Instance
    if (@($risky).Count) { Add-F 3 'Security' "$(@($risky).Count) optional features that widen the attack surface are enabled" }
    $lg = @(Rows $run 'AG_Drift_Logins')
    $sysadm = @($lg | Where-Object { $_.IsSysadmin -eq '1' -and $_.IsDisabled -notin 'True', '1' })
    if ($sysadm.Count -gt 10) { Add-F 2 'Security' "$($sysadm.Count) enabled logins have full administrator (sysadmin) rights" }
    $sa = $lg | Where-Object { $_.LoginName -eq 'sa' } | Select-Object -First 1
    if ($sa -and $sa.IsDisabled -notin 'True', '1') { Add-F 2 'Security' 'The sa login is enabled' }
    $ls = @(Rows $run 'AG_Drift_LinkedServers'); if ($ls.Count) { Add-F 3 'Security' "$($ls.Count) linked servers are defined" }
    $own = @(Rows $run 'Agent_Job_OwnerNotSA'); $usersOwn = @($own | Where-Object { $_.'Owner Is sa' -ne 'Yes' })
    if ($usersOwn.Count -gt 25) { Add-F 3 'Security' "$($usersOwn.Count) of $($own.Count) Agent jobs are owned by a named account, not sa" }

    # --- performance
    $st = @(Rows $run 'Stats_Snapshot1'); $nSt = 0; $old = 0; $hot = 0
    if ($st.Count -and -not ($st[0].PSObject.Properties.Name -contains 'StatCount')) {
        $nSt = $st.Count; $old = @($st | Where-Object { (N0 (Num $_.DaysOld)) -gt 90 }).Count; $hot = @($st | Where-Object { (N0 (Num $_.modification_counter)) -gt 100000 }).Count
    } else {
        foreach ($r in $st) { $nSt += [int](N0 (Num $r.StatCount)); $old += [int](N0 (Num $r.Over90Days)); $hot += [int](N0 (Num $r.HighModification)) }
    }
    if ($nSt -and ($old / $nSt -gt 0.25 -or $hot -gt 25)) { Add-F 2 'Performance' "$(C0 $old) of $(C0 $nSt) statistics are older than 90 days; $hot have over 100,000 changes since the last update" }
    $fr = @(Rows $run 'Index_Frag'); if ($fr.Count) { Add-F 3 'Performance' "$($fr.Count) large indexes are more than 20% fragmented" }
    $mi = @(Rows $run 'Indexes_Missing'); if ($mi.Count) { Add-F 3 'Performance' "$($mi.Count) missing-index suggestions from SQL Server" }
    $cand = @(Rows $run 'Indexes_To_Drop' | Where-Object { $_.IsPrimaryKey -ne 'Yes' -and $_.IndexType -eq 'NONCLUSTERED' })
    if ($cand.Count -and $null -ne $uptimeDays -and $uptimeDays -lt 30) { Add-F 3 'Performance' "$($cand.Count) non-clustered indexes were not read since the last restart" }

    # --- coverage and error log
    $dna = @(Rows $run 'Databases_Not_Audited'); if ($dna.Count) { Add-F 2 'Coverage' "$($dna.Count) database(s) could not be audited" }
    $lf = @($ev | Where-Object { (Txt $_.Text).Contains('Login failed') }); if ($lf.Count -ge 10) { Add-F 3 'Security' "$($lf.Count) failed logins in the error log" }

    # --- security checks
    $r_ = @(Rows $run 'Sec_DB_Settings')
    foreach ($ft in (Sort-Ord @($r_ | ForEach-Object { Txt $_.Finding } | Where-Object { $_ } | Select-Object -Unique))) { Add-F 2 'Security' "$ft in $(@($r_ | Where-Object { $_.Finding -eq $ft }).Count) database(s)" }
    $r_ = @(Rows $run 'Sec_DB_Guest' | Where-Object { -not ((InSet $_.IsSystemDb '1', 'True') -and $_.PermissionName -eq 'CONNECT') })
    if ($r_.Count) { Add-F 2 'Security' "The guest user has permissions in $((Uniq-Ord ($r_ | % { $_.DatabaseName })).Count) database(s)" }
    $r_ = @(Rows $run 'Sec_DB_Orphaned_Users'); if ($r_.Count) { Add-F 3 'Security' "$($r_.Count) database user(s) have no matching login (orphaned)" }
    $r_ = @(Rows $run 'Sec_DB_Owner_Sa_Mapping' | Where-Object { $_.Item -eq 'User mapped to sa' }); if ($r_.Count) { Add-F 2 'Security' "$($r_.Count) database user(s) are mapped to the sa login" }
    $r_ = @(Rows $run 'Sec_DB_User_Login_Name_Clash'); if ($r_.Count) { Add-F 2 'Security' "$($r_.Count) database user(s) share a name with a different server login" }
    $r_ = @(Rows $run 'Sec_DB_Public_Permissions'); if ($r_.Count) { Add-F 2 'Security' "Permissions are granted to the public role in $((Uniq-Ord ($r_ | % { $_.DatabaseName })).Count) database(s)" }
    $r_ = @(Rows $run 'Sec_DB_System_Object_Select'); if ($r_.Count) { Add-F 3 'Security' "$($r_.Count) non-default SELECT grant(s) on system tables or views" }
    $r_ = @(Rows $run 'Sec_DB_High_Impact_Permissions' | Where-Object { $_.Impact -eq 'High' }); if ($r_.Count) { Add-F 2 'Security' "$($r_.Count) high-impact permission grant(s) to users or roles" }
    $r_ = @(Rows $run 'Sec_DB_Fixed_Role_Members'); if ($r_.Count) { Add-F 3 'Security' "$($r_.Count) membership(s) of high-impact database roles (db_owner and similar)" }
    $r_ = @(Rows $run 'Sec_DB_Custom_Roles'); if (@($r_ | Where-Object { Txt $_.MemberOfRoles }).Count) { Add-F 3 'Security' 'User-defined roles that are members of fixed roles' }
    $r_ = @(Rows $run 'Sec_DB_Keys_Certs' | Where-Object { Txt $_.Finding }); if ($r_.Count) { Add-F 2 'Security' "$($r_.Count) encryption key or certificate problem(s)" }
    $r_ = @(Rows $run 'Sec_Logins_Policy' | Where-Object { Txt $_.Finding })
    $sa_ = @($r_ | Where-Object { (Txt $_.Finding).Contains('sa login') }); if ($sa_.Count) { Add-F 2 'Security' (Txt $sa_[0].Finding) }
    $pol = @($r_ | Where-Object { (Txt $_.Finding).Contains('policy') }); if ($pol.Count) { Add-F 2 'Security' "$($pol.Count) SQL login(s) do not enforce the password policy" }
    if (@(Rows $run 'Sec_Service_Accounts' | Where-Object { Txt $_.Finding }).Count) { Add-F 2 'Security' 'A SQL Server service runs with excessive rights' }
    $r_ = @(Rows $run 'Sec_Surface_Area' | Where-Object { (Txt $_.Finding) -and $_.Kind -eq 'Setting' }); if ($r_.Count) { Add-F 2 'Security' "$($r_.Count) server feature(s) widen the attack surface" }
    $sysa = @(Rows $run 'Sec_Server_Roles' | Where-Object { $_.Kind -eq 'Role member' -and $_.RoleName -eq 'sysadmin' -and -not (Starts $_.PrincipalName 'NT SERVICE') })
    if ($sysa.Count -gt 5) { Add-F 3 'Security' "$($sysa.Count) logins are sysadmin" }
    $unenc = 0; foreach ($r in (Rows $run 'Sec_Connection_Encryption')) { if ($r.Kind -eq 'Connections' -and (Txt $r.Value).ToUpper().EndsWith('FALSE')) { $unenc += [int](N0 (Num $r.ConnectionCount)) } }
    if ($unenc) { Add-F 3 'Security' "$unenc connection(s) were not encrypted when sampled" }
    $r_ = @(Rows $run 'Sec_Linked_Server_Context' | Where-Object { Txt $_.Finding }); if ($r_.Count) { Add-F 2 'Security' "$($r_.Count) linked server mapping(s) need review" }
    if ((SecOk 'Sec_Server_Audit') -and -not @(Rows $run 'Sec_Server_Audit' | Where-Object { $_.Kind -eq 'Server audit' }).Count) { Add-F 3 'Security' 'No server audit is configured' }

    # --- additional checks
    function Gt($r, [string]$k) { $v = Num $r.$k; if ($null -ne $v) { $v } else { 0.0 } }
    $r_ = @(Rows $run 'Disk_Io' | Where-Object { (Gt $_ 'NumReads') + (Gt $_ 'NumWrites') -ge 10000 })
    $slow = @($r_ | Where-Object { (Gt $_ 'ReadLatencyMs') -gt 20 -or (Gt $_ 'WriteLatencyMs') -gt $(if ($_.FileType -eq 'LOG') { 10 } else { 20 }) })
    if ($slow.Count) {
        $mx = ($slow | ForEach-Object { [math]::Max((Gt $_ 'ReadLatencyMs'), (Gt $_ 'WriteLatencyMs')) } | Measure-Object -Maximum).Maximum
        Add-F ($(if ($mx -gt 50) { 1 } else { 2 })) 'Storage' "$($slow.Count) database file(s) have slow disk response"
    }
    $r_ = @(Rows $run 'DBCC_Last_Good' | Where-Object { -not (InSet $_.IsSystemDb '1', 'True') -and (-not (Txt $_.LastGoodCheckDb) -or (N0 (Num $_.DaysAgo)) -gt 14) })
    if ($r_.Count) { Add-F 2 'Reliability' "$($r_.Count) user database(s) have no successful consistency check (CHECKDB) in the last 14 days" }
    $r_ = @(Rows $run 'Alerts_Operators')
    $exp_ = @($r_ | Where-Object { $_.Kind -eq 'Expected alert' }); $miss_ = @($exp_ | Where-Object { InSet $_.Notified '0', 'False' })
    if ((SecOk 'Alerts_Operators') -and $miss_.Count -and -not @($script:fs | Where-Object { $_.title.StartsWith('No SQL Agent alerts') }).Count) { Add-F 2 'Monitoring' "$(Pct $miss_.Count $exp_.Count) critical alerts have no notification set up" }
    $ops_ = @($r_ | Where-Object { $_.Kind -eq 'Operator' -and (InSet $_.IsEnabled '1', 'True') })
    if ((SecOk 'Alerts_Operators') -and -not $ops_.Count) { Add-F 2 'Monitoring' 'No enabled Agent operator is defined' }
    if ((SecOk 'Alerts_Operators') -and -not @($r_ | Where-Object { $_.Kind -eq 'Database Mail profile' }).Count) { Add-F 3 'Monitoring' 'No Database Mail profile is configured' }
    $dl = 0; foreach ($r in (Rows $run 'Deadlocks')) { $dl += (Gt $r 'DeadlockCount') }
    if ($dl) { Add-F ($(if ($dl -ge 10) { 2 } else { 3 })) 'Performance' "$([int]$dl) deadlock(s) are still in the system_health record" }
    $r_ = @(Rows $run 'Log_File_Health'); $big = @($r_ | Where-Object { (N0 (Num $_.VlfCount)) -gt 1000 })
    if ($big.Count) { Add-F ($(if (($big | ForEach-Object { Num $_.VlfCount } | Measure-Object -Maximum).Maximum -gt 10000) { 1 } else { 2 })) 'Reliability' "$($big.Count) transaction log(s) have a very high virtual log file count" }
    $pctg = @($r_ | Where-Object { (Txt $_.Growth).EndsWith('%') -and $_.DatabaseName -notin 'master', 'msdb', 'model' }); if ($pctg.Count) { Add-F 3 'Capacity' "$($pctg.Count) transaction log(s) grow by a percentage" }
    $r_ = @(Rows $run 'TempDB_Config' | Where-Object { Txt $_.Finding })
    if ($r_.Count) {
        $f_ = @($r_ | ForEach-Object { Txt $_.Finding } | Select-Object -Unique)
        Add-F ($(if (@($f_ | Where-Object { $_.Contains('data files') -or $_.Contains('same size') -or $_.Contains('same amount') }).Count) { 2 } else { 3 })) 'Performance' 'tempdb configuration can be improved'
    }
    $r_ = @(Rows $run 'Backup_Restore_Chain')
    $gap_ = @($r_ | Where-Object { $_.Kind -eq 'Log chain gap' -and $_.InAvailabilityGroup -in '0', 'False', '' })
    if ($gap_.Count) { Add-F 1 'Backups' "The log backup chain is broken for $((Uniq-Ord ($gap_ | % { $_.DatabaseName })).Count) database(s)" }
    if ((SecOk 'Backup_Restore_Chain') -and -not @($r_ | Where-Object { Starts $_.Kind 'Restore' }).Count) { Add-F 3 'Backups' 'No restore is recorded on this server in the last 90 days' }
    $r_ = @(Rows $run 'Backup_Location_Safety')
    $same_ = @($r_ | Where-Object { InSet $_.SameDriveAsData '1', 'True' }); if ($same_.Count) { Add-F 1 'Backups' "$((Uniq-Ord ($same_ | % { $_.DatabaseName })).Count) database(s) are backed up to the same drive as their data" }
    $nock_ = @($r_ | Where-Object { $_.BackupType -eq 'Full' -and (InSet $_.HasChecksum '0', 'False') }); if ($nock_.Count) { Add-F 3 'Backups' "$($nock_.Count) full backup(s) were taken without a checksum" }
    $r_ = @(Rows $run 'Agent_Job_Failures' | Where-Object { (N0 (Num $_.Failures7d)) -gt 0 }); if ($r_.Count) { Add-F 2 'Jobs' "$($r_.Count) Agent job(s) failed in the last 7 days" }
    $sp_ = @(Rows $run 'Suspect_Pages' | Where-Object { $_.Kind -eq 'Suspect page' -and (InSet $_.EventType '1', '2', '3') }); if ($sp_.Count) { Add-F 1 'Reliability' "$($sp_.Count) damaged page(s) are recorded in suspect_pages" }
    $r_ = @(Rows $run 'DB_Compat_Collation_Stats' | Where-Object { Txt $_.Finding })
    foreach ($ft in (Sort-Ord @($r_ | ForEach-Object { [regex]::Replace((Txt $_.Finding), '\d+', 'N') } | Select-Object -Unique))) {
        $hit = @($r_ | Where-Object { [regex]::Replace((Txt $_.Finding), '\d+', 'N') -eq $ft })
        Add-F ($(if ($ft.Contains('Collation')) { 2 } else { 3 })) 'Configuration' ("$(if ($hit.Count -eq 1) { $hit[0].Finding } else { $ft }) ($($hit.Count) database(s))")
    }
    foreach ($bm in $BlitzMap) {
        $hit = @($bl | Where-Object { Rx (Txt $_.Finding) $bm[0] }); if (-not $hit.Count) { continue }
        $dbn = Uniq-Ord ($hit | ForEach-Object { Txt $_.DatabaseName } | Where-Object { $_ })
        $n = if ($dbn.Count) { $dbn.Count } else { $hit.Count }
        Add-F $bm[1] $bm[2] ($bm[3].Replace('{n}', [string]$n))
    }
    $lf_ = @{}; foreach ($r in (Rows $run 'Licensing_Facts')) { $lf_[(Txt $r.Property)] = Txt $r.Value }
    $off_ = N0 (Num $lf_['Processors SQL Server cannot use (offline)'])
    if ($off_ -gt 0) { Add-F 2 'Capacity' "$(F0 $off_) of $(F0 (N0 (Num $lf_['Logical processors visible to the machine']))) processors are switched off for SQL Server" }
    $ro_ = @(Rows $run 'Recovery_Objectives')
    $gap_ = @($ro_ | Where-Object { $_.RecoveryModel -eq 'FULL' -and (N0 (Num $_.DataLossWindowMinutes)) -gt 120 })
    if ($gap_.Count) {
        $wg = ($gap_ | ForEach-Object { Num $_.DataLossWindowMinutes } | Measure-Object -Maximum).Maximum
        Add-F 2 'Backups' "Up to $(F0 ($wg / 60)) hours of data could be lost in $($gap_.Count) database(s)"
    }
    if ($ro_.Count -and -not @($ro_ | Where-Object { (N0 (Num $_.RestoresLast365d)) -gt 0 }).Count -and (Rows $run 'Backup_Details').Count) { Add-F 3 'Backups' 'No restore is recorded on this server in the last year' }
    foreach ($r in (Rows $run 'Growth_Forecast')) {
        $ml = Num $r.MonthsLeft
        if ($null -ne $ml -and $ml -lt 12) { Add-F ($(if ($ml -lt 6) { 2 } else { 3 })) 'Capacity' ("Drive $((Txt $r.Drive).TrimEnd([char]92)) would fill in about $(F0 $ml) months at the recent pace") }
    }
    $jh_ = @(Rows $run 'Jobs_Health'); $nv_ = @($jh_ | Where-Object { $_.Kind -eq 'Never run' }); $ov_ = @($jh_ | Where-Object { $_.Kind -eq 'Overlap' })
    if ($nv_.Count) { Add-F 3 'Jobs' "$($nv_.Count) enabled job(s) have never run" }
    if ($ov_.Count) { Add-F 3 'Jobs' "$($ov_.Count) case(s) of jobs running on top of each other" }
    $ds_ = @(Rows $run 'Design_Smells')
    foreach ($sm in (Sort-Ord @($ds_ | ForEach-Object { Txt $_.Smell } | Select-Object -Unique))) { Add-F 3 'Design' "${sm}: $(@($ds_ | Where-Object { $_.Smell -eq $sm }).Count) found" }
    $ple = Num $mem.PageLifeExpectancy
    if ($null -ne $ple -and $ple -lt 300) { Add-F 2 'Performance' "Memory is under pressure: page life expectancy is $(C0 $ple) seconds" }
    $du = @(Rows $run 'Databases_Unused'); $uu_ = @($du | Where-Object { $_.Verdict -eq 'No user activity seen' })
    $up_ = 0.0; foreach ($r in $du) { $u = N0 (Num $r.UptimeDays); if ($u -gt $up_) { $up_ = $u } }
    if ($uu_.Count -and $up_ -ge 14) { Add-F 3 'Capacity' "$($uu_.Count) database(s) show no user activity since SQL Server last started $(F0 $up_) days ago" }
    $r_ = @(Rows $run 'CPU_History' | Where-Object { $null -ne (Num $_.SqlCpuPercent) })
    if ($r_.Count) {
        $avg = ($r_ | ForEach-Object { Num $_.SqlCpuPercent } | Measure-Object -Average).Average; $hi = @($r_ | Where-Object { (Num $_.SqlCpuPercent) -ge 90 }).Count
        if ($avg -gt 70 -or $hi -gt $r_.Count * 0.25) { Add-F 3 'Performance' "SQL Server CPU averaged $(F0 $avg)% over the last $($r_.Count) minutes" }
    }
    $r_ = @(Rows $run 'Blocking_Now' | Where-Object { $b = Num $_.BlockingSessionId; $null -ne $b -and $b -ne 0 }); if ($r_.Count) { Add-F 3 'Performance' "$($r_.Count) session(s) were blocked when sampled" }
    $r_ = @(Rows $run 'Memory_Grants_Tempdb_Contention')
    $pg_ = @($r_ | Where-Object { $_.Kind -eq 'Pending memory grant' }); if ($pg_.Count) { Add-F 2 'Performance' "$($pg_.Count) query(ies) were waiting for a memory grant" }
    $tc_ = @($r_ | Where-Object { $_.Kind -eq 'tempdb allocation contention' }); if ($tc_.Count) { Add-F 3 'Performance' "$($tc_.Count) task(s) were waiting on tempdb allocation pages" }
    foreach ($r in (Rows $run 'Config_Hardening' | Where-Object { (Txt $_.Finding) -and -not (Txt $_.Finding).Contains('Trace flag') })) {
        Add-F ($(if ((Starts $r.Setting 'Max server memory') -or (Starts $r.Setting 'Windows power plan')) { 2 } else { 3 })) 'Configuration' "$($r.Setting): $($r.Finding)"
    }
    # virtualization
    $vp_ = @(Rows $run 'VM_Platform')
    $isVmw = [bool](@($vp_ | Where-Object { $_.Setting -eq 'Platform' -and (Starts $_.Value 'VMware') }).Count)
    $area_ = if ($isVmw) { 'Virtualization' } else { 'Configuration' }
    foreach ($r in ($vp_ | Where-Object { Txt $_.Finding })) {
        $hi2 = (Starts $r.Setting 'VMware Tools') -or (Starts $r.Setting 'VMXNET3') -or (Starts $r.Setting 'Max server memory') -or (Starts $r.Setting 'MAXDOP')
        Add-F ($(if ($hi2) { 2 } else { 3 })) $area_ "$($r.Setting): $($r.Finding)"
    }
    $hot_ = @(Rows $run 'Identity_Near_Limit' | Where-Object { (N0 (Num $_.PercentUsed)) -ge 80 })
    if ($hot_.Count) { Add-F ($(if (@($hot_ | Where-Object { (N0 (Num $_.PercentUsed)) -ge 95 }).Count) { 1 } else { 2 })) 'Reliability' "$($hot_.Count) identity column(s) are at 80% or more of their data type" }
    $r_ = @(Rows $run 'Untrusted_Constraints'); if ($r_.Count) { Add-F 3 'Design' "$($r_.Count) foreign key or check constraint(s) are disabled or not trusted" }
    $npk = @(Rows $run 'Tables_No_PK_Heaps' | Where-Object { InSet $_.HasPrimaryKey '0', 'False' })
    if ($npk.Count) { Add-F 3 'Design' "$($npk.Count) table(s) of 1,000+ rows have no primary key ($(@($npk | Where-Object { InSet $_.IsHeap '1', 'True' }).Count) are heaps)" }
    $ms = Rows $run 'Msdb_History' | Where-Object { $_.Name -eq 'msdb size (MB)' } | Select-Object -First 1
    if ($ms -and (N0 (Num $ms.Value)) -gt 10240) { Add-F 3 'Maintenance' "msdb is $(C0 ((Num $ms.Value) / 1024)) GB" }
    $r_ = @(Rows $run 'Error_Log_Hygiene' | Where-Object { $_.Kind -eq 'Log file' -and (N0 (Num $_.SizeMB)) -gt 100 }); if ($r_.Count) { Add-F 3 'Maintenance' "$($r_.Count) error log file(s) are over 100 MB" }
    $mf_ = @(Rows $run 'Mail_Failures' | Where-Object { $_.Kind -eq 'Mail error' }); if ($mf_.Count) { Add-F 2 'Monitoring' "Database Mail reported $($mf_.Count) error(s) in the last 7 days" }
    $r_ = @(Rows $run 'Autogrowth_Events'); $gr_ = 0; foreach ($r in $r_) { if ((Txt $r.EventName).Contains('grow')) { $gr_ += (Gt $r 'Events') } }
    $sh_ = @($r_ | Where-Object { (Txt $_.EventName).Contains('shrink') })
    if ($gr_ -gt 50) { Add-F 3 'Capacity' "$([int]$gr_) file autogrowth events in the last 7 days" }
    if ($sh_.Count) { $s = 0; foreach ($r in $sh_) { $s += (Gt $r 'Events') }; Add-F 3 'Maintenance' "$([int]$s) file shrink event(s) in the last 7 days" }
    $r_ = @(Rows $run 'Jobs_Owner_Agent')
    $om_ = @($r_ | Where-Object { $_.Kind -eq 'Job owner missing' }); if ($om_.Count) { Add-F 2 'Jobs' "$($om_.Count) Agent job(s) are owned by a login that no longer exists" }
    if (@($r_ | Where-Object { $_.Kind -eq 'Agent service' -and -not (Starts $_.Detail 'Running') }).Count) { Add-F 1 'Jobs' 'The SQL Server Agent service is not running' }
    $r_ = @(Rows $run 'Disabled_Triggers'); if ($r_.Count) { Add-F 3 'Design' "$($r_.Count) trigger(s) are disabled" }
    # a Managed Instance always reports build 12.0.2000.8 (= SQL Server 2014 RTM); Azure keeps it updated, so no build/support findings
    $bs = if ($adv.'Product Version' -and -not $run.IsMI) { Build-Status (Txt $adv.'Product Version') } else { $null }
    if ($bs) {
        $c = $bs.Cur; $l = $bs.Latest; $fd = 'dd MMM yyyy'
        if ($bs.OutOfSupport) { Add-F 1 'Reliability' "$($c.Name) is out of Microsoft support (extended support ended $($c.Extended.ToString($fd, $inv)))" }
        elseif ($bs.MainstreamOver) { Add-F 3 'Reliability' "$($c.Name) is in extended support only (mainstream support ended $($c.Mainstream.ToString($fd, $inv)))" }
        if ($bs.MonthsBehind -ge 12) { Add-F 2 'Reliability' "SQL Server is about $($bs.MonthsBehind) months of updates behind ($($c.Level) of $($c.Released.ToString('MMM yyyy', $inv)); the latest is $($l.Level) of $($l.Released.ToString('MMM yyyy', $inv)))" }
    }
    $r_ = @(Rows $run 'Index_Health_Check' | Where-Object { (N0 (Num $_.Priority)) -gt 0 -and (Txt $_.'Database Name').Trim() -and -not (Starts $_.Finding 'No Major Problems') })
    if ($r_.Count) { Add-F 3 'Indexes' "The index health check reported $($r_.Count) index issue(s) in $((Uniq-Ord ($r_ | % { $_.'Database Name' })).Count) database(s)" }
    $r_ = @(Rows $run 'Query_Cache_Check')
    if ($r_.Count) { $wq = @($r_ | Where-Object { (Txt $_.Warnings).Trim() }).Count; if ($wq) { Add-F 3 'Performance' "$wq of the $($r_.Count) most CPU-hungry cached queries carry plan warnings" } }
    $r_ = @(Rows $run 'Backup_Risk_Check' | Where-Object { (N0 (Num $_.RPOWorstCaseMinutes)) -gt 1440 }); if ($r_.Count) { Add-F 2 'Backups' "$($r_.Count) database(s) have a worst-case data loss window of more than 24 hours" }
    $r_ = @(Rows $run 'Compression_Opportunity')
    if ($r_.Count) { $t = 0.0; foreach ($r in $r_) { $t += (N0 (Num $r.SizeMB)) }; Add-F 3 'Capacity' "$($r_.Count) large table(s) and index(es) of 80 MB or more are not compressed ($(C0 ($t / 1024)) GB in total)" }
    $r_ = @(Rows $run 'Query_Store_State')
    $qsBad = @($r_ | Where-Object { (N0 (Num $_.ReadOnlyReason)) -gt 0 -or $_.ActualState -eq 'READ_ONLY' }); if ($qsBad.Count) { Add-F 2 'Performance' "Query Store is read-only in $($qsBad.Count) database(s)" }
    $qsOff = @($r_ | Where-Object { $_.ActualState -in 'OFF', '' }); if ($r_.Count -and $qsOff.Count -eq $r_.Count) { Add-F 3 'Performance' "Query Store is off in all $($r_.Count) user database(s)" }
    $r_ = @(Rows $run 'Orphaned_Windows_Logins'); if ($r_.Count) { Add-F 3 'Security' "$($r_.Count) Windows login(s) refer to accounts that no longer exist" }
    $r_ = @(Rows $run 'Index_Duplicates'); if ($r_.Count) { Add-F 3 'Indexes' "$($r_.Count) index(es) overlap another index on the same table" }

    # --- index review roll-up
    $ixOv = @(Rows $run 'Index_Overlap_Review'); $ixUn = @(Rows $run 'Index_Unused_Writes'); $ixDi = @(Rows $run 'Index_Disabled'); $ixLs = @(Rows $run 'Index_Lock_Settings')
    $ixLw = @(Rows $run 'Index_Lock_Waits'); $ixFp = @(Rows $run 'Index_QS_Forced_Plans')
    $ixCl = @($ixDi | Where-Object { Truthy $_.IsClustered })
    if ($ixCl.Count) { Add-F 1 'Indexes' "$($ixCl.Count) table(s) have a DISABLED clustered index, so the table cannot be read" }
    $ixBad = @($ixFp | Where-Object { (Txt $_.IndexName) -and ((((Txt $_.IndexExists) -ne '') -and -not (Truthy $_.IndexExists)) -or (Truthy $_.IndexIsDisabled)) })
    if ($ixBad.Count) { Add-F 2 'Performance' "$((Uniq-Ord ($ixBad | % { "$($_.DatabaseName)|$($_.PlanId)" })).Count) Query Store forced plan(s) use an index that is disabled or no longer exists" }
    $key = { param($r) "$($r.DatabaseName)|$($r.SchemaName)|$($r.TableName)|$($r.CandidateIndex)" }
    $cov = Uniq-Ord ($ixOv | Where-Object { Starts $_.Recommendation 'Drop candidate' } | ForEach-Object { & $key $_ })
    $mrg = Uniq-Ord ($ixOv | Where-Object { Starts $_.Recommendation 'Merge candidate' } | ForEach-Object { & $key $_ } | Where-Object { -not $cov.Contains($_) })
    $ixOff = @($ixDi | Where-Object { -not (Truthy $_.IsClustered) }); $ixLwb = @($ixLw | Where-Object { (N0 (Num $_.Total_Lock_Wait_Ms)) -ge 60000 })
    $parts = @()
    if ($cov.Count) { $parts += "$($cov.Count) fully covered by another index" }
    if ($mrg.Count) { $parts += "$($mrg.Count) that could be merged into another" }
    if ($ixUn.Count) { $sz = 0.0; foreach ($r in $ixUn) { $sz += (N0 (Num $r.IndexSize_MB)) }; $parts += "$($ixUn.Count) with no reads since the last restart ($(C1 ($sz / 1024)) GB)" }
    if ($ixLs.Count) { $parts += "$($ixLs.Count) with row or page locking switched off" }
    if ($ixOff.Count) { $parts += "$($ixOff.Count) disabled" }
    if ($ixLwb.Count) { $parts += "$($ixLwb.Count) with over a minute of lock waiting" }
    if ($parts.Count) { Add-F 3 'Indexes' ('Index review: ' + ($parts -join '; ')) }

    # --- DeepScan roll-up (only when the audit was run with -DeepScan)
    $dsMq = @(Rows $run 'Index_Missing_QS'); $dsPw = @(Rows $run 'Index_Plan_Warnings'); $dsCk = @(Rows $run 'Index_Clustered_Key_Review'); $dsPs = @(Rows $run 'Index_Physical_Stats')
    $dsCe = @(Rows $run 'Index_Compression_Estimate'); $dsCs = @(Rows $run 'Index_Columnstore_Health'); $dsPr = @(Rows $run 'Index_Partition_Review'); $dsKq = @(Rows $run 'Index_Key_Quality'); $dsSd = @(Rows $run 'Stats_Index_Detail')
    $dsMqBig = Uniq-Ord ($dsMq | Where-Object { (N0 (Num $_.Total_Duration_Ms)) -ge 60000 } | ForEach-Object { "$($_.DatabaseName)|$($_.SchemaName)|$($_.TableName)|$($_.EqualityColumns)" })
    $dsSk = @($dsPw | Where-Object { $_.FindingType -eq 'Implicit conversion' -and (Starts $_.Detail 'Seek Plan') })
    $dsLk = @($dsPw | Where-Object { $_.FindingType -in 'Key lookup', 'RID lookup' })
    $dsPg = @($dsPs | Where-Object { (N0 (Num $_.ForwardedRecords)) -ge 10000 -or ((Txt $_.AvgPageSpaceUsed_Pct) -ne '' -and (OrD (Num $_.AvgPageSpaceUsed_Pct) 100) -lt 70 -and (N0 (Num $_.Size_MB)) -ge 100) })
    $dsSv = 0.0; foreach ($r in $dsCe) { if ((Txt $r.EstSaving_MB) -ne '') { $dsSv += (N0 (Num $r.EstSaving_MB)) } }
    $dsCd = @($dsCs | Where-Object { (N0 (Num $_.DeletedPct)) -ge 10 })
    $dsNa = @($dsPr | Where-Object { $v = if ($_.PSObject.Properties.Name -contains 'IsAligned') { $_.IsAligned } else { '1' }; -not (Truthy $v) })
    $dsLq = @($dsKq | Where-Object { Txt $_.Finding }); $dsAs = @($dsSd | Where-Object { Truthy $_.AscendingKeyRisk })
    $parts = @()
    if ($dsMqBig.Count) { $parts += "$($dsMqBig.Count) missing-index suggestion(s) for queries that cost over a minute in Query Store" }
    if ($dsSk.Count) { $parts += "$($dsSk.Count) implicit conversion(s) stopping an index seek" }
    if ($dsLk.Count) { $parts += "$($dsLk.Count) key or RID lookup(s) in the heaviest cached plans" }
    if ($dsCk.Count) { $parts += "$($dsCk.Count) table(s) with a heap, GUID, non-unique or wide clustered key" }
    if ($dsPg.Count) { $parts += "$($dsPg.Count) index(es) or heap(s) with forwarded rows or low page density" }
    if ($dsAs.Count) { $parts += "$($dsAs.Count) date or identity-led index(es) at risk of stale-histogram plans" }
    if ($dsLq.Count) { $parts += "$($dsLq.Count) index(es) with a low-selectivity leading column" }
    if ($dsSv -ge 1024) { $parts += "about $(C0 ($dsSv / 1024)) GB estimated saving from page compression on the objects tested" }
    if ($dsCd.Count) { $parts += "$($dsCd.Count) columnstore index(es) with 10% or more deleted rows" }
    if ($dsNa.Count) { $parts += "$($dsNa.Count) partitioned index(es) not aligned with their table" }
    if ($parts.Count) { Add-F 3 'Indexes' ('DeepScan index review: ' + ($parts -join '; ')) }

    return @($script:fs | Sort-Object prio, area, idx)
}

# ------------------------------------------------------------------------------------------------------------ category, plain wording
function Get-Category($f) {
    $a = $f.area; $t = $f.title.ToLower()
    switch ($a) {
        'Backups' { return 'data' }
        'Availability group' { return 'ha' }
        { $_ -in 'Capacity', 'Storage' } { return 'cap' }
        'Security' { return 'sec' }
        { $_ -in 'Performance', 'Indexes', 'Design' } { return 'perf' }
        'Reliability' {
            if (Rx $t 'consistency check|damaged page') { return 'data' }
            if ($t.Contains('virtual log')) { return 'cap' }
            return 'ops'
        }
    }
    return 'ops'
}
$Plain = @(
    @('max server memory', 'SQL Server is allowed to take all of the machine{U+2019}s memory', 'With no limit set, SQL Server can starve the operating system and everything else on the machine.'),
    @('high performance', 'The server{U+2019}s power plan is not High performance', 'A power-saving plan slows the processors down and makes every query slower.'),
    @('switched off for sql server', 'Processors the machine has but SQL Server is not allowed to use', 'The hardware (and often its license cost) is paid for and sits idle.'),
    @('of data could be lost', 'More data could be lost after a failure than the business may expect', 'If log backups are far apart, everything since the last one is gone when the server fails.'),
    @('would fill in about', 'A disk drive will fill within a year at the recent pace', 'When a drive fills, databases stop accepting changes and applications stop.'),
    @('page life expectancy', 'Memory is under pressure: data is pushed out of memory within seconds', 'When SQL Server cannot keep its data in memory it reads the disk again and again, so everything slows down.'),
    @('no user activity since', 'Databases nobody has used since SQL Server last started', 'An unused database still costs disk, backup time and care, and may hold data nobody is looking after.'),
    @('sa login is enabled', 'The built-in "sa" administrator login is enabled', 'It is the most attacked account on any SQL Server.'),
    @('linked server', 'Linked servers that sign in with a stored or powerful login', 'A weak link to another server can expose both servers.'),
    @('password policy', 'SQL logins that ignore the password policy', 'Their passwords never expire and can be weak.'),
    @('widen the attack surface', 'Optional server features switched on that widen the attack surface', 'Each one is another way in if the server is attacked.'),
    @('public role', 'Permissions granted to every user of a database (the public role)', 'Everyone with access to the database gets them.'),
    @('high-impact permission', 'Accounts with very powerful permissions in databases', 'Mistakes or misuse by those accounts have a large effect.'),
    @('ownership chaining|trustworthy', 'Database settings that bypass normal security checks', 'They let code in one database act with the rights of another.'),
    @('share a name with a different', 'Database users that could map to the wrong login after a restore', 'Someone could silently get another person{U+2019}s access.'),
    @('encryption key or certificate', 'Weak or expired encryption keys and certificates', 'Encrypted data may not be as protected as assumed.'),
    @('collation differs', 'Database text-comparison settings differ from the server', 'Queries that join to temporary data can fail.'),
    @('tempdb configuration', 'The temporary database (tempdb) is not set up the recommended way', 'It can slow every busy application.'),
    @('query store', 'Query Store has stopped recording', 'No history is kept to explain slow queries.'),
    @('database mail', 'Database Mail is reporting errors', 'Alert and job emails may not be arriving.'),
    @('virtual log file', 'Transaction logs with far too many internal segments', 'Startup, restore and log backup are slower than they should be.'),
    @('agent job.*failed in the last 7 days|jobs? failed in the last', 'Scheduled jobs that failed this week', 'Work they should be doing is not happening.'),
    @('succeed less than', 'Scheduled jobs that often fail', 'They need attention before they stop working altogether.'),
    @('log backups were sent to nul', 'Transaction log backups are being thrown away', 'These databases can only be restored to their last full backup, not to a recent moment, and the log can grow without limit.'),
    @('no full backup in the last', 'Databases with no recent full backup', 'If the server failed today, recent data could not be restored.'),
    @('full recovery but no log backup', 'Databases missing their regular log backups', 'Without log backups the log keeps growing and a restore cannot reach a recent point in time.'),
    @('backup job .* fails often|backup job.*success', 'Backup jobs that fail regularly', 'A backup that fails quietly leaves less protection than anyone thinks.'),
    @('backed up to the same drive as their data', 'Backups stored on the same drive as the data', 'One drive failure would lose the data and its backup together.'),
    @('worst-case data loss', 'Long gaps between backups', 'After a failure, up to this much recent work could be lost.'),
    @('no restore is recorded', 'No restore test on record', 'A backup is only proven when it has been restored somewhere.'),
    @('drive .* (nearly full|getting full)', 'Disk drives running out of space', 'When a drive fills, databases stop accepting changes and applications fail.'),
    @('slow disk response', 'Slow disk response', 'Slow storage makes every application that uses these databases slower.'),
    @('log is .* and almost empty', 'Very large, mostly empty transaction logs', 'They hold disk space that other databases may need.'),
    @('no witness', 'Cluster could split in two with no tie-breaker', 'If the network between the servers is cut, neither side may know it should stay up.'),
    @('time out repeatedly|connections? to .* secondary', 'Repeated connection time-outs between servers in the group', 'The standby copies can fall behind or disconnect.'),
    @('out of microsoft support|extended support only|months of updates behind', 'SQL Server version or updates need attention', 'Versions without support get no security fixes.'),
    @('no successful consistency check', 'Databases never checked for corruption', 'Corruption found late may already be in every backup.'),
    @('alerts? .*(no notification|corruption|severity)|no enabled agent operator|no sql agent alerts', 'Nobody is warned when SQL Server reports a serious error', 'Serious problems can go unnoticed until users complain.'),
    @('send no email|do not send', 'Scheduled jobs that fail without telling anyone', 'Failures can go unnoticed for days.'),
    @('sysadmin|administrator', 'Many accounts with full administrator rights', 'Every such account can read, change or delete everything.'),
    @('agent service is not running', 'The scheduled-job service is stopped', 'No scheduled backups, maintenance or alerts are running.'),
    @('statistics are older', 'Out-of-date query statistics', 'Queries can pick slow plans.')
)
# a character outside ASCII is written as {U+XXXX} so this file stays plain ASCII
$Plain = $Plain | ForEach-Object { ,@($_ | ForEach-Object { [regex]::Replace($_, '\{U\+([0-9A-F]{4})\}', { param($mm) [string][char][Convert]::ToInt32($mm.Groups[1].Value, 16) }) }) }
function Issue-Key($f) {
    $t = [regex]::Replace($f.title, '^[\w .\-]+: ', '')
    $t = [regex]::Replace($t, '(?i)drive [a-z]:\\\\? ', 'drive ')
    $q = ((0x201C, 0x201D, 0x2018, 0x2019) | ForEach-Object { [string][char]$_ }) -join ''
    $t = [regex]::Replace($t, "[$q'`"][^$q'`"]+[$q'`"]", 'X')
    $t = [regex]::Replace($t, '\d[\d,.]*', 'N')
    return $t.ToLower().Trim()
}
function Plain-For($f) {
    $k = Issue-Key $f
    foreach ($p in $Plain) { if ((Rx $k $p[0]) -or (Rx $f.title.ToLower() $p[0])) { return $p } }
    return $null
}
$SummaryConseq = @(
    @('memory dump', 'SQL Server has already crashed or stalled at least once. If the cause is not found, it can happen again without warning.'),
    @('restarted within a day', 'A restart this recent means the other readings in this review are thin; run the audit again after a few busy days.'),
    @('(grow by a percentage|autogrowth)', 'Files grow in ever larger steps and pause the database while they do, usually at the busiest moment.'),
    @('not compressed', 'Disk space and memory are used faster than they need to be, which brings the full-drive date closer.')
)
$SummaryFallback = @{
    data = 'Recovery after a failure could lose recent data, or take much longer than the business expects.'
    ha   = 'After a failure the standby copy may be out of date or may not take over, so the outage lasts longer.'
    sec  = 'Settings that are too open raise the chance of a breach or of accidental damage to data.'
    ops  = 'The problem can go unnoticed and turn into an outage or a failed job that nobody sees.'
    cap  = 'Applications slow down and can stop when space or memory runs out.'
    perf = 'Applications get slower, and the slowdown tends to grow as the data grows.'
}
function Summary-Consequence($f) {
    $ph = Plain-For $f; if ($ph) { return $ph[2] }
    foreach ($c in $SummaryConseq) { if (Rx $f.title.ToLower() $c[0]) { return $c[1] } }
    $cat = Get-Category $f
    if ($SummaryFallback.ContainsKey($cat)) { return $SummaryFallback[$cat] } else { return $SummaryFallback['ops'] }
}

# ------------------------------------------------------------------------------------------------------------ the page
$SumCss = @'
:root{--brand:#16324f;--accent:#e5a823;--ink:#1c2430;--mut:#5b6573;--bg:#f5f7fa;--card:#fff;--line:#dde3ea;--h:#b3261e;--m:#b26a00;--l:#586474;--hbg:#fdecea;--mbg:#fff4e0;--lbg:#eef1f5}
@media(prefers-color-scheme:dark){:root{--ink:#e8ecf2;--mut:#a3adbb;--bg:#10151c;--card:#18202b;--line:#2b3644;--h:#ff8a80;--m:#ffc266;--l:#a3adbb;--hbg:#3a1d1b;--mbg:#3a2a12;--lbg:#222c38}}
*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--ink);font:16px/1.5 -apple-system,'Segoe UI',Roboto,Helvetica,Arial,sans-serif}
.wrap{max-width:980px;margin:0 auto;padding:0 20px}.hero{background:var(--brand);color:#fff;padding:28px 0 24px}.hero h1{margin:0 0 4px;font-size:28px}.hero p{margin:0;opacity:.85}
h2{font-size:20px;margin:34px 0 4px}.sub{color:var(--mut);font-size:14px}
.verdict{background:var(--card);border:1px solid var(--line);border-left:6px solid var(--accent);border-radius:8px;padding:16px 20px;margin:22px 0;font-size:18px}
.cards{display:grid;grid-template-columns:repeat(auto-fit,minmax(210px,1fr));gap:14px}
.card{background:var(--card);border:1px solid var(--line);border-radius:10px;padding:16px}.card h3{margin:0 0 6px;font-size:15px;color:var(--mut);font-weight:600}
.card .n{font-size:44px;font-weight:700;line-height:1}.card .n small{font-size:14px;font-weight:400;color:var(--mut)}
.card.ok .n{color:#2e7d32}.card.bad{border-top:4px solid var(--h)}.card.warn{border-top:4px solid var(--m)}.card.ok{border-top:4px solid #2e7d32}
.chips{margin-top:10px;display:flex;gap:6px;flex-wrap:wrap}
.chip{display:inline-block;border-radius:999px;padding:2px 10px;font-size:13px;font-weight:600;white-space:nowrap}
.chip.h{background:var(--hbg);color:var(--h)}.chip.m{background:var(--mbg);color:var(--m)}.chip.l{background:var(--lbg);color:var(--l)}
table{width:100%;border-collapse:collapse;background:var(--card);border:1px solid var(--line);border-radius:8px;overflow:hidden;margin-top:10px}
th{text-align:left;font-size:13px;color:var(--mut);padding:8px 12px;border-bottom:1px solid var(--line);background:var(--bg)}
td{padding:12px;vertical-align:top;border-bottom:1px solid var(--line)}tr:last-child td{border-bottom:0}td.sev{width:96px}
td b{display:block}td .who{display:block;color:var(--mut);font-size:13px}
.legend{display:grid;grid-template-columns:repeat(auto-fit,minmax(250px,1fr));gap:12px;margin-top:10px}.legend div{background:var(--card);border:1px solid var(--line);border-radius:8px;padding:12px 14px;font-size:14px}
.note{background:var(--card);border:1px solid var(--line);border-radius:8px;padding:12px 16px;margin-top:12px;color:var(--mut);font-size:14px}
footer{margin:40px 0 30px;color:var(--mut);font-size:13px}
@media print{body{background:#fff}.hero{background:#fff;color:#000;border-bottom:3px solid #000}}
'@
$BucketDefs = @(
    @{ key = 'data'; label = 'Backups and recovery'; cats = @('data') },
    @{ key = 'set'; label = 'Settings and security'; cats = @('ops', 'sec') },
    @{ key = 'ha'; label = 'Availability groups'; cats = @('ha') },
    @{ key = 'spd'; label = 'Space and speed'; cats = @('cap', 'perf') }
)
$Sev = @{ 1 = @('High', 'h'); 2 = @('Medium', 'm'); 3 = @('Low', 'l') }
function S($n, [string]$one, [string]$many) { if ($n -eq 1) { $one } else { $many } }

function Build-Summary($runs, [string]$customer, [string]$preparedBy) {
    Build-PeerBackups $runs
    $ok = @(); $miss = @()
    foreach ($run in $runs) { if (Is-Unreachable $run) { $miss += $run.Server } else { $ok += , [pscustomobject]@{ Run = $run; Fs = @(Get-Findings $run); Cap = $null } } }
    $caps = @()
    foreach ($o in $ok) {
        $m = @(Rows $o.Run 'Memory_Snapshot1')[0]; $a = @(Rows $o.Run 'Instance_Info_Advanced')[0]
        $c = if ($m) { Parse-Dt $m.CaptureDate_10 } else { $null }; if (-not $c -and $a) { $c = Parse-Dt $a.CaptureDate }
        if ($c) { $caps += $c }
    }
    $when = if ($caps.Count) { ($caps | Measure-Object -Minimum).Minimum.ToString('yyyy-MM-dd HH:mm', $inv) } else { '' }
    $hasAg = [bool](@($ok | Where-Object { @(Rows $_.Run 'AG_Replicas').Count }).Count)
    $nsrv = $ok.Count
    $buckets = @()
    foreach ($bk in $BucketDefs) {
        $items = @(); foreach ($o in $ok) { foreach ($f in $o.Fs) { if ($bk.cats -contains (Get-Category $f)) { $items += , [pscustomobject]@{ Srv = $o.Run.Server; F = $f } } } }
        $n = @{}; foreach ($p in 1, 2, 3) { $n[$p] = @($items | Where-Object { $_.F.prio -eq $p }).Count }
        $groups = [ordered]@{}
        foreach ($it in $items) {
            if ($it.F.prio -gt 2) { continue }
            $ph = Plain-For $it.F
            $head = if ($ph) { $ph[1] } else { [regex]::Replace($it.F.title, '^[\w .\-]+: ', '') }
            $k = if ($ph) { $head } else { Issue-Key $it.F }
            if (-not $groups.Contains($k)) { $groups[$k] = [pscustomobject]@{ prio = $it.F.prio; f = $it.F; head = $head; servers = New-Object 'System.Collections.Generic.List[string]'; n = 0; idx = $groups.Count } }
            $g = $groups[$k]
            if ($it.F.prio -lt $g.prio) { $g.prio = $it.F.prio; $g.f = $it.F }
            $g.n++
            if (-not $g.servers.Contains($it.Srv)) { $g.servers.Add($it.Srv) }
        }
        $rows = @($groups.Values | Sort-Object @{ e = { $_.prio } }, @{ e = { -$_.servers.Count } }, @{ e = { -$_.n } }, @{ e = { $_.idx } })
        $buckets += , [pscustomobject]@{ key = $bk.key; label = $bk.label; n = $n; rows = $rows }
    }
    $tot = @{}; foreach ($p in 1, 2, 3) { $tot[$p] = 0; foreach ($b in $buckets) { $tot[$p] += $b.n[$p] } }
    $o = New-Object System.Text.StringBuilder
    [void]$o.AppendLine('<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">')
    [void]$o.AppendLine("<title>$(Esc $customer) - SQL Server health check summary</title><style>$SumCss</style></head><body>")
    $whenTxt = if ($when) { ' on ' + (Esc $when) } else { '' }
    [void]$o.AppendLine("<div class=`"hero`"><div class=`"wrap`"><h1>SQL Server health check: summary</h1><p>$(Esc $customer) &middot; $nsrv server$(S $nsrv '' 's') checked$whenTxt</p></div></div><div class=`"wrap`">")
    if ($tot[1] + $tot[2] -eq 0) { $verdict = 'No high or medium priority problems were found.' }
    else { $verdict = "<b>$($tot[1] + $tot[2]) problems need attention</b>: $($tot[1]) high priority and $($tot[2]) medium priority." + $(if ($tot[3]) { " A further $($tot[3]) low-priority notes are good to know." } else { '' }) }
    [void]$o.AppendLine("<div class=`"verdict`">$verdict</div>")
    if ($miss.Count) { [void]$o.AppendLine("<div class=`"note`"><b>Not checked:</b> $(Esc ($miss -join ', ')) could not be reached, so nothing is said about $(S $miss.Count 'it' 'them').</div>") }
    [void]$o.AppendLine('<div class="cards">')
    foreach ($b in $buckets) {
        if ($b.key -eq 'ha' -and -not $hasAg) { [void]$o.AppendLine('<div class="card ok"><h3>Availability groups</h3><div class="n">None<small> in use</small></div><div class="chips"><span class="chip l">Nothing to report</span></div></div>'); continue }
        $pm = $b.n[1] + $b.n[2]; $cls = if ($b.n[1]) { 'bad' } elseif ($b.n[2]) { 'warn' } else { 'ok' }
        $chips = ''; foreach ($p in 1, 2, 3) { if ($b.n[$p]) { $chips += "<span class=`"chip $($Sev[$p][1])`">$($b.n[$p]) $($Sev[$p][0].ToLower())</span>" } }
        if (-not $chips) { $chips = '<span class="chip l">Nothing found</span>' }
        [void]$o.AppendLine("<div class=`"card $cls`"><h3>$(Esc $b.label)</h3><div class=`"n`">$pm<small> problem$(S $pm '' 's')</small></div><div class=`"chips`">$chips</div></div>")
    }
    [void]$o.AppendLine('</div>')
    [void]$o.AppendLine('<h2>How serious is each level?</h2><div class="legend"><div><span class="chip h">High</span><br>A risk to your ability to recover data or keep the service running, or something already failing. Fix soon.</div><div><span class="chip m">Medium</span><br>Weakens protection or reliability. Plan the fix for the next maintenance window.</div><div><span class="chip l">Low</span><br>Good practice, no urgency. Counted above but not listed below.</div></div>')
    foreach ($b in $buckets) {
        if ($b.key -eq 'ha' -and -not $hasAg) { continue }
        [void]$o.AppendLine("<h2>$(Esc $b.label)</h2>")
        if (-not $b.rows.Count) {
            $low = if ($b.n[3]) { " $($b.n[3]) low-priority note$(S $b.n[3] '' 's')." } else { '' }
            [void]$o.AppendLine("<p class=`"sub`">No high or medium priority problems found.$low</p>"); continue
        }
        [void]$o.AppendLine('<table><tr><th>Priority</th><th>What we found</th><th>If it is not fixed</th></tr>')
        foreach ($g in $b.rows) {
            $f = $g.f; $head = $g.head
            $sevName = $Sev[[int]$g.prio][0]; $c2 = $Sev[[int]$g.prio][1]
            $ns = $g.servers.Count
            $where = if ($nsrv -gt 1 -and $ns -eq $nsrv) { 'all servers' } elseif ($ns -ne 1) { "$ns servers" } else { '1 server' }
            $cnt = if ($g.n -gt $ns) { "$($g.n) occurrences, " } else { '' }
            [void]$o.AppendLine("<tr><td class=`"sev`"><span class=`"chip $c2`">$sevName</span></td><td><b>$(Esc $head)</b><span class=`"who`">$cnt$where</span></td><td>$(Esc (Summary-Consequence $f))</td></tr>")
        }
        [void]$o.AppendLine('</table>')
        if ($b.n[3]) { [void]$o.AppendLine("<p class=`"sub`">Plus $($b.n[3]) low-priority note$(S $b.n[3] '' 's') in this area.</p>") }
    }
    $sendDirs = @($runs | ForEach-Object { $_.Folder } | Select-Object -Unique)
    [void]$o.AppendLine("<footer>$(if ($preparedBy) { 'Prepared by ' + (Esc $preparedBy) + ' &middot; ' })generated $((Get-Date).ToString('yyyy-MM-dd HH:mm', $inv)) from the audit data. This describes the servers as they were when checked; it is not a guarantee of future behavior.</footer></div></body></html>")
    return $o.ToString()
}

# '27 of 41' reads as '27 (66%)' (not in 'showing', 'top', sizes ...).
function Counts-As-Share([string]$text) {
    $ev = {
        param($m)
        $pre = $text.Substring([math]::Max(0, $m.Index - 14), [math]::Min(14, $m.Index)).ToLower()
        $end = $m.Index + $m.Length; $post = $text.Substring($end, [math]::Min(14, $text.Length - $end)).ToLower().TrimStart()
        foreach ($k in 'showing', 'first ', 'top ', 'majority', 'page ') { if ($pre.Contains($k)) { return $m.Value } }
        if ($post.StartsWith('mb') -or $post.StartsWith('rows') -or $post.StartsWith('gb')) { return $m.Value }
        $a = [double]($m.Groups[1].Value -replace ',', ''); $b = [double]($m.Groups[2].Value -replace ',', '')
        if (-not $b -or $a -gt $b) { return $m.Value }
        $pc = 100 * $a / $b
        return ('{0} ({1}%)' -f $m.Groups[1].Value, $(if ($pc -gt 0 -and $pc -lt 1) { '<1' } else { F0 $pc }))
    }
    return [regex]::Replace($text, '(?<![\w.])(\d[\d,]*) of (\d[\d,]*)(?![\d.]*\w*%)', [Text.RegularExpressions.MatchEvaluator]$ev)
}

# ------------------------------------------------------------------------------------------------------------ main
$folders = @(@($RunFolder) + @($MoreFolders) | ForEach-Object { $_ -split ',' } | Where-Object { $_.Trim() } | ForEach-Object { (Resolve-Path -LiteralPath $_.Trim()).Path })
foreach ($f in $folders) { if (-not (Test-Path -LiteralPath (Join-Path $f 'RunLog.csv'))) { throw "Not an audit run folder (no RunLog.csv): $f" } }
$runs = @(Load-Runs $folders)
if (-not $runs.Count) { throw 'No servers found in that run folder.' }
foreach ($r in $runs) { Write-Host ("  {0,-20} from {1}" -f $r.Server, (Split-Path -Leaf $r.Folder)) }
if (-not $Customer) { $Customer = 'Your SQL Servers' }
$html = Build-Summary $runs $Customer $PreparedBy
$html = Counts-As-Share $html
if (-not $Out) { $Out = Join-Path $folders[0] 'Summary.html' }
[IO.File]::WriteAllText($Out, $html, (New-Object Text.UTF8Encoding($false)))
Write-Host "Summary written: $Out  ($([math]::Round($html.Length / 1KB)) KB, $($runs.Count) server(s))"
if ($Open) { Start-Process $Out }
