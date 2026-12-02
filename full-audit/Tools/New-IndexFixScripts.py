#!/usr/bin/env python3
"""New-IndexFixScripts.py: turn one audit run's index findings into SCRIPT FILES a person reviews and runs. Nothing is ever executed here.

    python New-IndexFixScripts.py <run folder> --server <name as in the CSV file names> [--out <folder>] [--batch-size 10] [--min-create-ms 60000]

Reads the CSV output of the Index_* / Stats_* checks in the run folder and writes, into --out (default <run folder>\\Fixes_<server>):
    README.md                      what is here, in what order, with every rule and the caveats
    Batch-T<tier>-<nn>-DISABLE.sql    disable a batch of indexes   (tier 1 covered and unread, 2 covered but read or long-unused, 3 unused only)
    Batch-T<tier>-<nn>-RESTORE.sql    undo it: rebuild the disabled indexes, recreate any that were dropped
    Batch-T<tier>-<nn>-DROP.sql       remove them for good, only after the rollback window and only with @ApprovedBy set
    Merge-<nn>.sql / Merge-<nn>-RESTORE.sql   widen an index and disable the one it absorbs / put both back
    Create-Proposals.sql           validated missing-index proposals (new indexes), each with its write-cost note
    Stats-Update.sql               UPDATE STATISTICS for the tables whose statistics are stale
    Maintenance-Suggestions.md     index-maintenance job settings and the exclusion list for the indexes being disabled
    Index-Review-Decisions.csv     every index considered, its tier and why;  Not-Scripted.csv: what was left out and why
    Application-Handoff.csv                 indexes to change in the application too, if an application owns the schema

Every generated script: @Execute = 0 by default (it only reports what it WOULD do), a pre-change check for each index at run time, a result set of
what happened, and a header with what it changes and how to undo it. Stdlib only.
"""
import argparse, csv, datetime as dt, os, re, sys

csv.field_size_limit(2**31 - 1)

def safe(s): return re.sub(r'[\\/:*?"<>|\s]+', '_', s).strip('_')[:60]
def truthy(x): return str(x).strip().lower() in ('1', 'true', 'yes')
def num(x):
    try: return float(str(x).replace(',', ''))
    except (ValueError, TypeError): return None
def q(n): return '[' + n.replace(']', ']]') + ']'
def lit(s): return "N'" + str(s).replace("'", "''") + "'"
def nlit(s): return 'NULL' if s in (None, '') else lit(s)
def key3(r, s='SchemaName', t='TableName'): return (r['DatabaseName'].lower(), r[s].lower(), r[t].lower())

class Run:
    def __init__(self, folder, server):
        self.folder, self.server = folder, server
    def ran_ok(self, check):
        """The run log says this check ran and returned (a check that finds nothing writes no CSV file)."""
        p = os.path.join(self.folder, 'RunLog.csv')
        if not os.path.exists(p): return False
        with open(p, newline='', encoding='utf-8-sig') as fh:
            return any(r.get('Check') == check and r.get('Status') in ('OK', 'PARTIAL') and (r.get('Server') == self.server or r.get('Label') == self.server) for r in csv.DictReader(fh))
    def rows(self, check):
        p = os.path.join(self.folder, f'{check}_{safe(self.server)}.csv')
        if not os.path.exists(p): return [] if self.ran_ok(check) else None      # None = the check was not part of the run; [] = it ran and found nothing
        with open(p, newline='', encoding='utf-8-sig') as fh: return list(csv.DictReader(fh))

TIER_RULES = {
    1: ('Covered by another index and not read since the server restarted', 7, 'one week'),
    2: ('Covered by another index but read, or unread over a long window that includes a month-end', 14, 'two weeks, including a month-end'),
    3: ('Unread since the server restarted (no covering index); a month-end has passed but the window is shorter', 30, 'a month, including a month-end'),
}

def split_cols(sql_list):
    return re.findall(r'\[(?:[^\]]|\]\])+\]', sql_list or '')

def create_sql(d, extra=(), drop_existing=False, online=False, name=None):
    keys = d['KeyColumnsSql']
    inc = split_cols(d.get('IncludeColumnsSql'))
    have = {c.lower() for c in split_cols(keys)} | {c.lower() for c in inc}
    for c in extra:
        if q(c).lower() not in have: inc.append(q(c)); have.add(q(c).lower())
    s = f"CREATE {'UNIQUE ' if truthy(d['IsUnique']) else ''}NONCLUSTERED INDEX {q(name or d['IndexName'])} ON {q(d['SchemaName'])}.{q(d['TableName'])} ({keys})"
    if inc: s += f" INCLUDE ({', '.join(inc)})"
    if d.get('FilterDefinition'): s += f" WHERE {d['FilterDefinition']}"
    opts = [f"PAD_INDEX = {'ON' if truthy(d['PadIndex']) else 'OFF'}"]
    if (num(d['Fill_Factor']) or 0) > 0: opts.append(f"FILLFACTOR = {int(num(d['Fill_Factor']))}")
    opts += [f"IGNORE_DUP_KEY = {'ON' if truthy(d['IgnoreDupKey']) else 'OFF'}",
             f"STATISTICS_NORECOMPUTE = {'ON' if truthy(d.get('StatsNoRecompute')) else 'OFF'}",
             f"ALLOW_ROW_LOCKS = {'ON' if truthy(d['AllowRowLocks']) else 'OFF'}", f"ALLOW_PAGE_LOCKS = {'ON' if truthy(d['AllowPageLocks']) else 'OFF'}"]
    if d.get('Compression') in ('NONE', 'ROW', 'PAGE'): opts.append(f"DATA_COMPRESSION = {d['Compression']}")
    if drop_existing: opts.append('DROP_EXISTING = ON')
    if online: opts.append('ONLINE = ON')
    s += f" WITH ({', '.join(opts)})"
    if truthy(d.get('DataSpaceIsPartitionScheme')): s += f" ON {q(d['DataSpaceName'])}({q(d['PartitionColumn'])})"
    elif d.get('DataSpaceName'): s += f" ON {q(d['DataSpaceName'])}"
    return s

def scriptable(d):
    """A definition that can be turned back into one faithful CREATE statement."""
    if d is None: return False, 'definition not captured (the index is not in Index_Definitions)'
    if d.get('Compression') == 'MIXED': return False, 'partitions use different compression: one statement cannot restore it'
    if truthy(d.get('DataSpaceIsPartitionScheme')) and not d.get('PartitionColumn'): return False, 'partitioned index without a readable partition column'
    if not d.get('KeyColumnsSql'): return False, 'no key columns captured'
    return True, ''

# ------------------------------------------------------------------------------------------------------------------------------ script text
def header(title, server, what, undo, lines=()):
    h = ['/*', f'  {title}', f'  Server: {server}   Generated: {dt.datetime.now():%Y-%m-%d %H:%M}   By: New-IndexFixScripts.py (the audit never runs this)', '',
         f'  WHAT THIS CHANGES: {what}', f'  HOW TO UNDO: {undo}']
    for l in lines: h.append('  ' + l)
    h += ['', '  It does NOTHING until @Execute = 1. Run it first as it is: the result set says what it would do and which items it would skip, and why.',
          '  Run it in SSMS (or sqlcmd -I) connected to the server named above. Read every SKIPPED row before setting @Execute = 1.', '*/']
    return '\n'.join(h)

CHK_COMMON = """DECLARE @oid int = OBJECT_ID(QUOTENAME(@s) + N~.~ + QUOTENAME(@t));
DECLARE @iid int = (SELECT index_id FROM sys.indexes WHERE object_id = @oid AND name = @i);
IF @oid IS NULL OR @iid IS NULL BEGIN SET @skip = N~index not found~; RETURN; END
IF EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = @oid AND index_id = @iid AND (type <> 2 OR is_primary_key = 1 OR is_unique_constraint = 1 OR is_unique = 1))
BEGIN SET @skip = N~protected: not a plain nonclustered index (primary key, unique or clustered)~; RETURN; END
IF EXISTS (SELECT 1 FROM sys.foreign_keys WHERE referenced_object_id = @oid AND key_index_id = @iid) BEGIN SET @skip = N~referenced by a foreign key~; RETURN; END
IF OBJECT_ID(N~sys.query_store_plan~) IS NOT NULL AND EXISTS (SELECT 1 FROM sys.database_query_store_options WHERE actual_state IN (1, 2))
   AND EXISTS (SELECT 1 FROM sys.query_store_plan AS p WHERE p.is_forced_plan = 1 AND CHARINDEX(QUOTENAME(@i), CONVERT(nvarchar(max), p.query_plan)) > 0)
BEGIN SET @skip = N~used by a Query Store forced plan~; RETURN; END"""

def disable_script(server, batch_id, tier, items, online):
    why, days, window = TIER_RULES[tier]
    vals = ',\n'.join(f"    ({i + 1}, {lit(x['db'])}, {lit(x['schema'])}, {lit(x['table'])}, {lit(x['index'])}, {nlit(x.get('keep'))}, {int(x['reads'])}, {int(x['writes'])}, {lit(x['reason'])})" for i, x in enumerate(items))
    h = header(f'{batch_id}  DISABLE  ({len(items)} indexes, tier {tier}: {why})', server,
               'ALTER INDEX ... DISABLE on each listed index. A disabled index keeps its definition but stops being maintained and used; queries and writes get cheaper, but a query that needed it may slow down.',
               f'Run {batch_id}-RESTORE.sql (ALTER INDEX ... REBUILD brings every disabled index back).',
               [f'ROLLBACK WINDOW: leave these disabled for {window} ({days} days at least) before {batch_id}-DROP.sql, and watch batch jobs, integrations and reports through at least one month-end if the tier says so.',
                'If an application owns this schema it may recreate the index: remove it in the application too (see Application-Handoff.csv).',
                'Never REBUILD an index in this batch by hand or through a maintenance job: a rebuild re-enables it (see Maintenance-Suggestions.md for the exclusion list).'])
    body = f"""
SET NOCOUNT ON;
DECLARE @Execute bit = 0;                 -- 0 = report only. 1 = disable every index that passes all the checks below.
DECLARE @ExtraReadsAllowed bigint = 0;    -- an index read MORE than (reads at the audit + this) since the server restarted is skipped

CREATE TABLE #Items (Seq int NOT NULL, DbName sysname, SchemaName sysname, TableName sysname, IndexName sysname, KeepIndex sysname NULL, ReadsAtAudit bigint, WritesAtAudit bigint, Reason nvarchar(300));
INSERT INTO #Items VALUES
{vals};
CREATE TABLE #Result (Seq int, DbName sysname, SchemaName sysname, TableName sysname, IndexName sysname, Outcome nvarchar(30), Detail nvarchar(500));

DECLARE @up int = DATEDIFF(DAY, (SELECT sqlserver_start_time FROM sys.dm_os_sys_info), GETDATE());
PRINT N'Server up ' + CONVERT(nvarchar(10), @up) + N' day(s). Usage counters restart with the server: the audit decided on the counters it saw then.';
IF {tier} = 3 AND @up < 30 PRINT N'WARNING: a tier 3 batch rests on "no reads since the restart"; with less than 30 days of uptime that is thin evidence.';

DECLARE @chk nvarchar(max) = N'
{CHK_COMMON}
IF @keep IS NOT NULL AND NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = @oid AND name = @keep AND is_disabled = 0) BEGIN SET @skip = N~the covering index is missing or disabled~; RETURN; END
IF EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = @oid AND index_id = @iid AND is_disabled = 1) BEGIN SET @skip = N~already disabled~; RETURN; END
IF EXISTS (SELECT 1 FROM sys.dm_db_index_usage_stats AS u WHERE u.database_id = DB_ID() AND u.object_id = @oid AND u.index_id = @iid AND u.user_seeks + u.user_scans + u.user_lookups > @maxreads)
BEGIN SET @skip = N~read since the audit (more than it was read when audited)~; RETURN; END';
SET @chk = REPLACE(@chk, N'~', N'''');

DECLARE @seq int, @db sysname, @s sysname, @t sysname, @i sysname, @keep sysname, @reads bigint, @skip nvarchar(500), @proc nvarchar(400), @cmd nvarchar(max), @max bigint;
DECLARE cur CURSOR LOCAL FAST_FORWARD FOR SELECT Seq, DbName, SchemaName, TableName, IndexName, KeepIndex, ReadsAtAudit FROM #Items ORDER BY Seq;
OPEN cur;
FETCH NEXT FROM cur INTO @seq, @db, @s, @t, @i, @keep, @reads;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @skip = NULL; SET @max = @reads + @ExtraReadsAllowed;
    IF DB_ID(@db) IS NULL BEGIN SET @skip = N'database not found'; END
    ELSE BEGIN
        SET @proc = QUOTENAME(@db) + N'.sys.sp_executesql';
        EXEC @proc @chk, N'@s sysname, @t sysname, @i sysname, @keep sysname, @maxreads bigint, @skip nvarchar(500) OUTPUT', @s = @s, @t = @t, @i = @i, @keep = @keep, @maxreads = @max, @skip = @skip OUTPUT;
    END
    IF @skip IS NOT NULL BEGIN INSERT INTO #Result VALUES (@seq, @db, @s, @t, @i, N'SKIPPED', @skip); END
    ELSE IF @Execute = 0 BEGIN INSERT INTO #Result VALUES (@seq, @db, @s, @t, @i, N'WOULD DISABLE', N'passed every check'); END
    ELSE BEGIN
        BEGIN TRY
            SET @cmd = N'ALTER INDEX ' + QUOTENAME(@i) + N' ON ' + QUOTENAME(@db) + N'.' + QUOTENAME(@s) + N'.' + QUOTENAME(@t) + N' DISABLE;';
            EXEC (@cmd);
            INSERT INTO #Result VALUES (@seq, @db, @s, @t, @i, N'DISABLED', CONVERT(nvarchar(30), GETDATE(), 120));
        END TRY
        BEGIN CATCH
            INSERT INTO #Result VALUES (@seq, @db, @s, @t, @i, N'FAILED', LEFT(ERROR_MESSAGE(), 500));
        END CATCH
    END
    FETCH NEXT FROM cur INTO @seq, @db, @s, @t, @i, @keep, @reads;
END
CLOSE cur; DEALLOCATE cur;
SELECT r.Seq, r.DbName, r.SchemaName, r.TableName, r.IndexName, r.Outcome, r.Detail, i.ReadsAtAudit, i.WritesAtAudit, i.Reason
FROM #Result AS r JOIN #Items AS i ON i.Seq = r.Seq ORDER BY r.Seq;
"""
    return h + '\n' + body

def restore_script(server, batch_id, items, online):
    vals = ',\n'.join(f"    ({i + 1}, {lit(x['db'])}, {lit(x['schema'])}, {lit(x['table'])}, {lit(x['index'])}, {nlit(x.get('create'))})" for i, x in enumerate(items))
    rb = 'ALTER INDEX ... REBUILD WITH (ONLINE = ON)' if online else 'ALTER INDEX ... REBUILD (this edition cannot rebuild online: the table is locked while each index rebuilds, so run it in a quiet window)'
    h = header(f'{batch_id}  RESTORE  ({len(items)} indexes)', server,
               f'{rb} on each index of the batch that is DISABLED (it comes back into use); an index that has been DROPPED is recreated from its captured definition. Rebuilding takes time and log space in proportion to the index size.',
               f'Run {batch_id}-DISABLE.sql again.', ['Run this if a batch job, integration or report regressed, or when the rollback decision is "put it back".'])
    online_opt = ' WITH (ONLINE = ON)' if online else ''
    body = f"""
SET NOCOUNT ON;
DECLARE @Execute bit = 0;                 -- 0 = report only. 1 = rebuild / recreate.

CREATE TABLE #Items (Seq int NOT NULL, DbName sysname, SchemaName sysname, TableName sysname, IndexName sysname, CreateSql nvarchar(max) NULL);
INSERT INTO #Items VALUES
{vals};
CREATE TABLE #Result (Seq int, DbName sysname, SchemaName sysname, TableName sysname, IndexName sysname, Outcome nvarchar(30), Detail nvarchar(500));

DECLARE @chk nvarchar(max) = N'
DECLARE @oid int = OBJECT_ID(QUOTENAME(@s) + N~.~ + QUOTENAME(@t));
IF @oid IS NULL BEGIN SET @state = N~NO TABLE~; RETURN; END
SELECT @state = CASE WHEN is_disabled = 1 THEN N~DISABLED~ ELSE N~ENABLED~ END FROM sys.indexes WHERE object_id = @oid AND name = @i;
IF @state IS NULL SET @state = N~MISSING~;';
SET @chk = REPLACE(@chk, N'~', N'''');

DECLARE @seq int, @db sysname, @s sysname, @t sysname, @i sysname, @create nvarchar(max), @state nvarchar(20), @proc nvarchar(400), @cmd nvarchar(max);
DECLARE cur CURSOR LOCAL FAST_FORWARD FOR SELECT Seq, DbName, SchemaName, TableName, IndexName, CreateSql FROM #Items ORDER BY Seq;
OPEN cur;
FETCH NEXT FROM cur INTO @seq, @db, @s, @t, @i, @create;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @state = NULL;
    IF DB_ID(@db) IS NULL BEGIN SET @state = N'NO DATABASE'; END
    ELSE BEGIN
        SET @proc = QUOTENAME(@db) + N'.sys.sp_executesql';
        EXEC @proc @chk, N'@s sysname, @t sysname, @i sysname, @state nvarchar(20) OUTPUT', @s = @s, @t = @t, @i = @i, @state = @state OUTPUT;
    END
    IF @state = N'ENABLED' BEGIN INSERT INTO #Result VALUES (@seq, @db, @s, @t, @i, N'NOTHING TO DO', N'the index is enabled'); END
    ELSE IF @state IN (N'NO DATABASE', N'NO TABLE') BEGIN INSERT INTO #Result VALUES (@seq, @db, @s, @t, @i, N'SKIPPED', @state); END
    ELSE IF @state = N'DISABLED'
    BEGIN
        IF @Execute = 0 BEGIN INSERT INTO #Result VALUES (@seq, @db, @s, @t, @i, N'WOULD REBUILD', N'the index is disabled'); END
        ELSE BEGIN
            BEGIN TRY
                SET @cmd = N'ALTER INDEX ' + QUOTENAME(@i) + N' ON ' + QUOTENAME(@db) + N'.' + QUOTENAME(@s) + N'.' + QUOTENAME(@t) + N' REBUILD{online_opt};';
                EXEC (@cmd);
                INSERT INTO #Result VALUES (@seq, @db, @s, @t, @i, N'REBUILT', CONVERT(nvarchar(30), GETDATE(), 120));
            END TRY
            BEGIN CATCH
                INSERT INTO #Result VALUES (@seq, @db, @s, @t, @i, N'FAILED', LEFT(ERROR_MESSAGE(), 500));
            END CATCH
        END
    END
    ELSE IF @create IS NULL BEGIN INSERT INTO #Result VALUES (@seq, @db, @s, @t, @i, N'MISSING', N'the index no longer exists and its definition was not captured: recreate it by hand'); END
    ELSE IF @Execute = 0 BEGIN INSERT INTO #Result VALUES (@seq, @db, @s, @t, @i, N'WOULD RECREATE', N'the index no longer exists; it would be created from its captured definition'); END
    ELSE
    BEGIN
        BEGIN TRY
            SET @proc = QUOTENAME(@db) + N'.sys.sp_executesql';
            EXEC @proc @create;
            INSERT INTO #Result VALUES (@seq, @db, @s, @t, @i, N'RECREATED', CONVERT(nvarchar(30), GETDATE(), 120));
        END TRY
        BEGIN CATCH
            INSERT INTO #Result VALUES (@seq, @db, @s, @t, @i, N'FAILED', LEFT(ERROR_MESSAGE(), 500));
        END CATCH
    END
    FETCH NEXT FROM cur INTO @seq, @db, @s, @t, @i, @create;
END
CLOSE cur; DEALLOCATE cur;
SELECT * FROM #Result ORDER BY Seq;
"""
    return h + '\n' + body

def drop_script(server, batch_id, items):
    vals = ',\n'.join(f"    ({i + 1}, {lit(x['db'])}, {lit(x['schema'])}, {lit(x['table'])}, {lit(x['index'])})" for i, x in enumerate(items))
    defs = '\n'.join(f"  {x['create']};" for x in items)
    h = header(f'{batch_id}  DROP  ({len(items)} indexes)', server,
               'DROP INDEX on each listed index that is currently DISABLED. This is the removal: space is freed and the definition is gone.',
               f'Run {batch_id}-RESTORE.sql: it recreates a dropped index from the definition captured by the audit (also kept below).',
               [f'Run ONLY after the rollback window of {batch_id}-DISABLE.sql has passed with no regression, and only for indexes that were approved for removal. Set @ApprovedBy (name and date): with @Execute = 1 the script refuses to run without it.',
                'If an application owns the schema, remove each index there too (Application-Handoff.csv), or an upgrade may recreate it.', '',
                'DEFINITIONS (to recreate by hand if needed):', defs])
    body = f"""
SET NOCOUNT ON;
DECLARE @Execute bit = 0;
DECLARE @ApprovedBy nvarchar(100) = NULL;   -- e.g. N'J. Smith 2026-11-20 change #1234'. Required when @Execute = 1.
IF @Execute = 1 AND (@ApprovedBy IS NULL OR LEN(LTRIM(RTRIM(@ApprovedBy))) = 0)
BEGIN
    RAISERROR(N'@Execute = 1 needs @ApprovedBy: who approved removing these indexes, and when.', 16, 1);
    RETURN;
END

CREATE TABLE #Items (Seq int NOT NULL, DbName sysname, SchemaName sysname, TableName sysname, IndexName sysname);
INSERT INTO #Items VALUES
{vals};
CREATE TABLE #Result (Seq int, DbName sysname, SchemaName sysname, TableName sysname, IndexName sysname, Outcome nvarchar(30), Detail nvarchar(500));

DECLARE @chk nvarchar(max) = N'
DECLARE @oid int = OBJECT_ID(QUOTENAME(@s) + N~.~ + QUOTENAME(@t));
IF @oid IS NULL BEGIN SET @skip = N~table not found~; RETURN; END
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = @oid AND name = @i) BEGIN SET @skip = N~already gone~; RETURN; END
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = @oid AND name = @i AND is_disabled = 1) BEGIN SET @skip = N~not disabled: only a disabled index is dropped (disable first, wait out the window)~; RETURN; END
IF EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = @oid AND name = @i AND (type <> 2 OR is_primary_key = 1 OR is_unique_constraint = 1 OR is_unique = 1)) BEGIN SET @skip = N~protected: not a plain nonclustered index~; RETURN; END';
SET @chk = REPLACE(@chk, N'~', N'''');

DECLARE @seq int, @db sysname, @s sysname, @t sysname, @i sysname, @skip nvarchar(500), @proc nvarchar(400), @cmd nvarchar(max);
DECLARE cur CURSOR LOCAL FAST_FORWARD FOR SELECT Seq, DbName, SchemaName, TableName, IndexName FROM #Items ORDER BY Seq;
OPEN cur;
FETCH NEXT FROM cur INTO @seq, @db, @s, @t, @i;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @skip = NULL;
    IF DB_ID(@db) IS NULL BEGIN SET @skip = N'database not found'; END
    ELSE BEGIN
        SET @proc = QUOTENAME(@db) + N'.sys.sp_executesql';
        EXEC @proc @chk, N'@s sysname, @t sysname, @i sysname, @skip nvarchar(500) OUTPUT', @s = @s, @t = @t, @i = @i, @skip = @skip OUTPUT;
    END
    IF @skip IS NOT NULL BEGIN INSERT INTO #Result VALUES (@seq, @db, @s, @t, @i, N'SKIPPED', @skip); END
    ELSE IF @Execute = 0 BEGIN INSERT INTO #Result VALUES (@seq, @db, @s, @t, @i, N'WOULD DROP', N'disabled and passed the checks'); END
    ELSE BEGIN
        BEGIN TRY
            SET @cmd = N'DROP INDEX ' + QUOTENAME(@i) + N' ON ' + QUOTENAME(@db) + N'.' + QUOTENAME(@s) + N'.' + QUOTENAME(@t) + N';';
            EXEC (@cmd);
            INSERT INTO #Result VALUES (@seq, @db, @s, @t, @i, N'DROPPED', N'approved by ' + @ApprovedBy + N' at ' + CONVERT(nvarchar(30), GETDATE(), 120));
        END TRY
        BEGIN CATCH
            INSERT INTO #Result VALUES (@seq, @db, @s, @t, @i, N'FAILED', LEFT(ERROR_MESSAGE(), 500));
        END CATCH
    END
    FETCH NEXT FROM cur INTO @seq, @db, @s, @t, @i;
END
CLOSE cur; DEALLOCATE cur;
SELECT * FROM #Result ORDER BY Seq;
"""
    return h + '\n' + body

def merge_script(server, batch_id, items, restore):
    cols = 'Seq int NOT NULL, DbName sysname, SchemaName sysname, TableName sysname, KeepIndex sysname, CandidateIndex sysname, ' + ('OldKeepSql nvarchar(max)' if restore else 'NewKeepSql nvarchar(max)')
    vals = ',\n'.join(f"    ({i + 1}, {lit(x['db'])}, {lit(x['schema'])}, {lit(x['table'])}, {lit(x['keep'])}, {lit(x['index'])}, {lit(x['old_sql'] if restore else x['new_sql'])})" for i, x in enumerate(items))
    if not restore:
        h = header(f'{batch_id}  MERGE  ({len(items)} merge(s))', server,
                   'Per merge, in this order: (1) recreate the KEEP index with the extra INCLUDE columns (CREATE INDEX ... WITH DROP_EXISTING = ON, one statement: the old keep index is replaced in place); (2) DISABLE the index it now covers.',
                   f'Run {batch_id}-RESTORE.sql: it recreates the keep index with its ORIGINAL definition and rebuilds the disabled one.',
                   ['Step 2 runs only if step 1 succeeded. The new keep index is larger (more INCLUDE columns) and costs more per write: look at Index_Write_Cost first.',
                    'If an application owns the schema, change the index there too (Application-Handoff.csv).'])
        action = 'new'
    else:
        h = header(f'{batch_id}  MERGE RESTORE  ({len(items)} merge(s))', server, 'Recreates each KEEP index with its original definition (DROP_EXISTING = ON) and rebuilds the index that was disabled.',
                   f'Run {batch_id}.sql again.', [])
        action = 'old'
    body = f"""
SET NOCOUNT ON;
DECLARE @Execute bit = 0;                 -- 0 = report only.

CREATE TABLE #Items ({cols});
INSERT INTO #Items VALUES
{vals};
CREATE TABLE #Result (Seq int, DbName sysname, SchemaName sysname, TableName sysname, IndexName sysname, Step nvarchar(40), Outcome nvarchar(30), Detail nvarchar(500));

DECLARE @chk nvarchar(max) = N'
DECLARE @oid int = OBJECT_ID(QUOTENAME(@s) + N~.~ + QUOTENAME(@t));
IF @oid IS NULL BEGIN SET @skip = N~table not found~; RETURN; END
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = @oid AND name = @keep AND type = 2) BEGIN SET @skip = N~the keep index was not found~; RETURN; END
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = @oid AND name = @cand AND type = 2) BEGIN SET @skip = N~the covered index was not found~; RETURN; END
IF @restore = 0
BEGIN
    IF EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = @oid AND name = @keep AND is_disabled = 1) BEGIN SET @skip = N~the keep index is disabled~; RETURN; END
    IF EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = @oid AND name = @cand AND (is_primary_key = 1 OR is_unique_constraint = 1 OR is_unique = 1)) BEGIN SET @skip = N~protected: the covered index enforces uniqueness~; RETURN; END
    IF EXISTS (SELECT 1 FROM sys.foreign_keys AS f JOIN sys.indexes AS i ON i.object_id = f.referenced_object_id AND i.index_id = f.key_index_id WHERE f.referenced_object_id = @oid AND i.name = @cand) BEGIN SET @skip = N~the covered index is referenced by a foreign key~; RETURN; END
    IF OBJECT_ID(N~sys.query_store_plan~) IS NOT NULL AND EXISTS (SELECT 1 FROM sys.database_query_store_options WHERE actual_state IN (1, 2))
       AND EXISTS (SELECT 1 FROM sys.query_store_plan AS p WHERE p.is_forced_plan = 1 AND (CHARINDEX(QUOTENAME(@cand), CONVERT(nvarchar(max), p.query_plan)) > 0 OR CHARINDEX(QUOTENAME(@keep), CONVERT(nvarchar(max), p.query_plan)) > 0))
    BEGIN SET @skip = N~a Query Store forced plan uses one of the two indexes~; RETURN; END
END';
SET @chk = REPLACE(@chk, N'~', N'''');

DECLARE @seq int, @db sysname, @s sysname, @t sysname, @keep sysname, @cand sysname, @sqltext nvarchar(max), @skip nvarchar(500), @proc nvarchar(400), @cmd nvarchar(max), @restore bit = {1 if restore else 0};
DECLARE cur CURSOR LOCAL FAST_FORWARD FOR SELECT Seq, DbName, SchemaName, TableName, KeepIndex, CandidateIndex, {'OldKeepSql' if restore else 'NewKeepSql'} FROM #Items ORDER BY Seq;
OPEN cur;
FETCH NEXT FROM cur INTO @seq, @db, @s, @t, @keep, @cand, @sqltext;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @skip = NULL;
    IF DB_ID(@db) IS NULL BEGIN SET @skip = N'database not found'; END
    ELSE BEGIN
        SET @proc = QUOTENAME(@db) + N'.sys.sp_executesql';
        EXEC @proc @chk, N'@s sysname, @t sysname, @keep sysname, @cand sysname, @restore bit, @skip nvarchar(500) OUTPUT', @s = @s, @t = @t, @keep = @keep, @cand = @cand, @restore = @restore, @skip = @skip OUTPUT;
    END
    IF @skip IS NOT NULL BEGIN INSERT INTO #Result VALUES (@seq, @db, @s, @t, @keep, N'checks', N'SKIPPED', @skip); END
    ELSE IF @Execute = 0 BEGIN INSERT INTO #Result VALUES (@seq, @db, @s, @t, @keep, N'both steps', N'WOULD RUN', N'passed every check'); END
    ELSE
    BEGIN
        BEGIN TRY
            SET @proc = QUOTENAME(@db) + N'.sys.sp_executesql';
            EXEC @proc @sqltext;
            INSERT INTO #Result VALUES (@seq, @db, @s, @t, @keep, N'{'1 recreate keep (old definition)' if restore else '1 recreate keep (wider)'}', N'DONE', CONVERT(nvarchar(30), GETDATE(), 120));
            SET @cmd = N'ALTER INDEX ' + QUOTENAME(@cand) + N' ON ' + QUOTENAME(@db) + N'.' + QUOTENAME(@s) + N'.' + QUOTENAME(@t) + N' {'REBUILD' if restore else 'DISABLE'};';
            EXEC (@cmd);
            INSERT INTO #Result VALUES (@seq, @db, @s, @t, @cand, N'2 {'rebuild covered index' if restore else 'disable covered index'}', N'DONE', CONVERT(nvarchar(30), GETDATE(), 120));
        END TRY
        BEGIN CATCH
            INSERT INTO #Result VALUES (@seq, @db, @s, @t, @keep, N'failed', N'FAILED', LEFT(ERROR_MESSAGE(), 500));
        END CATCH
    END
    FETCH NEXT FROM cur INTO @seq, @db, @s, @t, @keep, @cand, @sqltext;
END
CLOSE cur; DEALLOCATE cur;
SELECT * FROM #Result ORDER BY Seq;
"""
    return h + '\n' + body

def create_script(server, items):
    vals = ',\n'.join(f"    ({i + 1}, {lit(x['db'])}, {lit(x['schema'])}, {lit(x['table'])}, {lit(x['name'])}, {lit(x['lead'])}, {lit(x['sql'])}, {lit(x['note'])})" for i, x in enumerate(items))
    undo = '\n'.join(f"  DROP INDEX {q(x['name'])} ON {q(x['db'])}.{q(x['schema'])}.{q(x['table'])};" for x in items)
    h = header(f'CREATE PROPOSALS  ({len(items)} new indexes)', server,
               'CREATE INDEX for each proposal that passes the checks. Each is a missing-index request seen in the Query Store plans of queries that cost over a minute in total; an index takes space and slows every write to its table.',
               'Drop the index (statements below).',
               ['Each proposal has a WRITE-COST note: look at it before running, and create one index at a time in a quiet window, then re-measure (Index_QS_Top_Offenders, Index_Write_Cost).',
                'If an application owns the table, add it there too (Application-Handoff.csv).', '', 'UNDO:', undo])
    body = f"""
SET NOCOUNT ON;
DECLARE @Execute bit = 0;                 -- 0 = report only. 1 = create the proposals that pass the checks.

CREATE TABLE #Items (Seq int NOT NULL, DbName sysname, SchemaName sysname, TableName sysname, IndexName sysname, LeadKeys nvarchar(max), CreateSql nvarchar(max), WriteCostNote nvarchar(600));
INSERT INTO #Items VALUES
{vals};
CREATE TABLE #Result (Seq int, DbName sysname, SchemaName sysname, TableName sysname, IndexName sysname, Outcome nvarchar(30), Detail nvarchar(500), WriteCostNote nvarchar(600));

DECLARE @chk nvarchar(max) = N'
DECLARE @oid int = OBJECT_ID(QUOTENAME(@s) + N~.~ + QUOTENAME(@t));
IF @oid IS NULL BEGIN SET @skip = N~table not found~; RETURN; END
IF EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = @oid AND name = @i) BEGIN SET @skip = N~an index with this name already exists~; RETURN; END
DECLARE @other sysname = (SELECT TOP (1) i.name FROM sys.indexes AS i CROSS APPLY (
    SELECT STUFF((SELECT N~, ~ + c.name FROM sys.index_columns AS ic JOIN sys.columns AS c ON c.object_id = ic.object_id AND c.column_id = ic.column_id
                  WHERE ic.object_id = i.object_id AND ic.index_id = i.index_id AND ic.is_included_column = 0 AND ic.key_ordinal > 0 ORDER BY ic.key_ordinal
                  FOR XML PATH(~~), TYPE).value(~.~, ~nvarchar(max)~), 1, 2, N~~) AS k) AS kk
    WHERE i.object_id = @oid AND i.index_id > 0 AND i.is_hypothetical = 0 AND (kk.k = @lead OR CHARINDEX(@lead + N~, ~, kk.k) = 1));
IF @other IS NOT NULL BEGIN SET @skip = N~an index already starts with these key columns: ~ + @other + N~ (widen it instead)~; RETURN; END';
SET @chk = REPLACE(@chk, N'~', N'''');

DECLARE @seq int, @db sysname, @s sysname, @t sysname, @i sysname, @lead nvarchar(max), @create nvarchar(max), @note nvarchar(600), @skip nvarchar(500), @proc nvarchar(400);
DECLARE cur CURSOR LOCAL FAST_FORWARD FOR SELECT Seq, DbName, SchemaName, TableName, IndexName, LeadKeys, CreateSql, WriteCostNote FROM #Items ORDER BY Seq;
OPEN cur;
FETCH NEXT FROM cur INTO @seq, @db, @s, @t, @i, @lead, @create, @note;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @skip = NULL;
    IF DB_ID(@db) IS NULL BEGIN SET @skip = N'database not found'; END
    ELSE BEGIN
        SET @proc = QUOTENAME(@db) + N'.sys.sp_executesql';
        EXEC @proc @chk, N'@s sysname, @t sysname, @i sysname, @lead nvarchar(max), @skip nvarchar(500) OUTPUT', @s = @s, @t = @t, @i = @i, @lead = @lead, @skip = @skip OUTPUT;
    END
    IF @skip IS NOT NULL BEGIN INSERT INTO #Result VALUES (@seq, @db, @s, @t, @i, N'SKIPPED', @skip, @note); END
    ELSE IF @Execute = 0 BEGIN INSERT INTO #Result VALUES (@seq, @db, @s, @t, @i, N'WOULD CREATE', N'passed every check', @note); END
    ELSE BEGIN
        BEGIN TRY
            SET @proc = QUOTENAME(@db) + N'.sys.sp_executesql';
            EXEC @proc @create;
            INSERT INTO #Result VALUES (@seq, @db, @s, @t, @i, N'CREATED', CONVERT(nvarchar(30), GETDATE(), 120), @note);
        END TRY
        BEGIN CATCH
            INSERT INTO #Result VALUES (@seq, @db, @s, @t, @i, N'FAILED', LEFT(ERROR_MESSAGE(), 500), @note);
        END CATCH
    END
    FETCH NEXT FROM cur INTO @seq, @db, @s, @t, @i, @lead, @create, @note;
END
CLOSE cur; DEALLOCATE cur;
SELECT * FROM #Result ORDER BY Seq;
"""
    return h + '\n' + body

def stats_script(server, items):
    vals = ',\n'.join(f"    ({i + 1}, {lit(x['db'])}, {lit(x['schema'])}, {lit(x['table'])}, {lit(x['opt'])}, {lit(x['reason'])})" for i, x in enumerate(items))
    h = header(f'STATISTICS UPDATE  ({len(items)} tables)', server,
               'UPDATE STATISTICS on each listed table. It rewrites no data, but it reads the table (a full scan or a sample) and makes plans that use those statistics recompile on their next run.',
               'Nothing to undo: new statistics replace old ones. (A plan that was good only by luck may change; Query Store shows it.)',
               ['Run in a quiet window, a few tables at a time; the order is by how stale each table is. Stale statistics are a more common cause of "an index is not used" than a bad index: do this BEFORE judging an index by its plan.'])
    body = f"""
SET NOCOUNT ON;
DECLARE @Execute bit = 0;

CREATE TABLE #Items (Seq int NOT NULL, DbName sysname, SchemaName sysname, TableName sysname, Opt nvarchar(60), Reason nvarchar(300));
INSERT INTO #Items VALUES
{vals};
CREATE TABLE #Result (Seq int, DbName sysname, SchemaName sysname, TableName sysname, Outcome nvarchar(30), Detail nvarchar(500));

DECLARE @seq int, @db sysname, @s sysname, @t sysname, @opt nvarchar(60), @why nvarchar(300), @cmd nvarchar(max), @full nvarchar(400);
DECLARE cur CURSOR LOCAL FAST_FORWARD FOR SELECT Seq, DbName, SchemaName, TableName, Opt, Reason FROM #Items ORDER BY Seq;
OPEN cur;
FETCH NEXT FROM cur INTO @seq, @db, @s, @t, @opt, @why;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @full = QUOTENAME(@db) + N'.' + QUOTENAME(@s) + N'.' + QUOTENAME(@t);
    IF DB_ID(@db) IS NULL OR OBJECT_ID(@full) IS NULL BEGIN INSERT INTO #Result VALUES (@seq, @db, @s, @t, N'SKIPPED', N'database or table not found'); END
    ELSE IF @Execute = 0 BEGIN INSERT INTO #Result VALUES (@seq, @db, @s, @t, N'WOULD UPDATE', @opt + N' (' + @why + N')'); END
    ELSE BEGIN
        BEGIN TRY
            SET @cmd = N'UPDATE STATISTICS ' + @full + N' WITH ' + @opt + N';';
            EXEC (@cmd);
            INSERT INTO #Result VALUES (@seq, @db, @s, @t, N'UPDATED', @opt + N' at ' + CONVERT(nvarchar(30), GETDATE(), 120));
        END TRY
        BEGIN CATCH
            INSERT INTO #Result VALUES (@seq, @db, @s, @t, N'FAILED', LEFT(ERROR_MESSAGE(), 500));
        END CATCH
    END
    FETCH NEXT FROM cur INTO @seq, @db, @s, @t, @opt, @why;
END
CLOSE cur; DEALLOCATE cur;
SELECT * FROM #Result ORDER BY Seq;
"""
    return h + '\n' + body

# ------------------------------------------------------------------------------------------------------------------------------ selection
def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('run'); ap.add_argument('--server', required=True); ap.add_argument('--out')
    ap.add_argument('--batch-size', type=int, default=10, help='indexes per DISABLE script (default 10)')
    ap.add_argument('--min-create-ms', type=float, default=60000, help='a missing-index proposal needs queries that cost at least this much in Query Store (default 60,000 ms)')
    a = ap.parse_args()
    R = Run(a.run, a.server)
    out = a.out or os.path.join(a.run, f'Fixes_{safe(a.server)}')
    os.makedirs(out, exist_ok=True)

    overlap = R.rows('Index_Overlap_Review'); unused = R.rows('Index_Unused_Writes'); defs_rows = R.rows('Index_Definitions')
    if overlap is None and unused is None: sys.exit(f'No Index_Overlap_Review / Index_Unused_Writes output for {a.server} in {a.run}: run the audit first.')
    overlap, unused = overlap or [], unused or []
    defs = {(d['DatabaseName'].lower(), d['SchemaName'].lower(), d['TableName'].lower(), d['IndexName'].lower()): d for d in (defs_rows or [])}
    forced = {(r['DatabaseName'].lower(), (r.get('IndexName') or '').lower()) for r in (R.rows('Index_QS_Forced_Plans') or []) if r.get('IndexName')}
    fkparent = {(r['DatabaseName'].lower(), r['ParentSchema'].lower(), r['ParentTable'].lower(), (r.get('ParentIndexName') or '').lower()) for r in (R.rows('Index_FK_Dependencies') or []) if r.get('ParentIndexName')}
    cdc = {key3(r) for r in (R.rows('Index_Replication_CDC') or [])}
    already_off = {(r['DatabaseName'].lower(), r['SchemaName'].lower(), r['TableName'].lower(), (r.get('IndexName') or '').lower()) for r in (R.rows('Index_Disabled') or [])}
    cap = (R.rows('Index_Rebuild_Capability') or [{}])[0]
    online = (cap.get('OnlineRebuild') or '').startswith('Yes')

    decisions, notscripted = [], []
    def ident(r, idx='CandidateIndex'): return (r['DatabaseName'].lower(), r['SchemaName'].lower(), r['TableName'].lower(), r[idx].lower())
    def excluded(db, s, t, ix):
        k = (db.lower(), s.lower(), t.lower(), ix.lower())
        if (db.lower(), s.lower(), t.lower()) in cdc: return 'the table uses change data capture, change tracking or replication'
        if (db.lower(), ix.lower()) in forced: return 'a Query Store forced plan uses an index with this name'
        if k in fkparent: return 'a foreign key references this index'
        if k in already_off: return 'already disabled'
        return None

    items = {}                                            # (db,schema,table,index) -> item
    for r in overlap:
        rec = r.get('Recommendation') or ''
        if not rec.startswith('Drop candidate'): continue
        k = ident(r)
        if k in items: continue
        why = excluded(r['DatabaseName'], r['SchemaName'], r['TableName'], r['CandidateIndex'])
        base = dict(db=r['DatabaseName'], schema=r['SchemaName'], table=r['TableName'], index=r['CandidateIndex'], keep=r['KeepIndex'],
                    reads=int(num(r.get('Cand_Reads')) or 0), writes=int(num(r.get('Cand_Writes')) or 0), size=num(r.get('Cand_Size_MB')) or 0)
        if why: notscripted.append((base['db'], base['schema'], base['table'], base['index'], 'covered by ' + base['keep'], why)); continue
        base['tier'] = 1 if base['reads'] == 0 else 2
        base['reason'] = f"covered by {base['keep']}" + (' and not read' if base['reads'] == 0 else f", but read {base['reads']:,} times since the restart")
        items[k] = base
    for r in unused:
        k = (r['DatabaseName'].lower(), r['SchemaName'].lower(), r['TableName'].lower(), r['IndexName'].lower())
        if k in items: continue
        why = excluded(r['DatabaseName'], r['SchemaName'], r['TableName'], r['IndexName'])
        base = dict(db=r['DatabaseName'], schema=r['SchemaName'], table=r['TableName'], index=r['IndexName'], keep=None, reads=0, writes=int(num(r.get('User_Writes')) or 0), size=num(r.get('IndexSize_MB')) or 0)
        conf = r.get('Confidence', 'Low')
        if why: notscripted.append((base['db'], base['schema'], base['table'], base['index'], 'no reads since restart', why)); continue
        if conf == 'Low': notscripted.append((base['db'], base['schema'], base['table'], base['index'], 'no reads since restart', f"confidence is Low (server up {r.get('UptimeDays', '?')} days, month-end passed: {r.get('MonthEndPassed', '?')}): too thin to disable on its own")); continue
        base['tier'] = 2 if conf == 'Higher' else 3
        base['reason'] = f"no reads since the restart (confidence {conf}, server up {r.get('UptimeDays', '?')} days)"
        items[k] = base
    # a covering index that is itself being disabled: point at the one that stays
    for it in items.values():
        seen = set()
        while it.get('keep') and (it['db'].lower(), it['schema'].lower(), it['table'].lower(), it['keep'].lower()) in items and it['keep'] not in seen:
            seen.add(it['keep'])
            nxt = items[(it['db'].lower(), it['schema'].lower(), it['table'].lower(), it['keep'].lower())]
            if nxt.get('keep'): it['keep'] = nxt['keep']
            else: it['keep'] = None; it['reason'] += ' (its covering index is also being disabled and covers nothing further: review)'; break
    for it in items.values():
        if it.get('keep') and it['reason'].startswith('covered by '): it['reason'] = re.sub(r'^covered by \S+', 'covered by ' + it['keep'], it['reason'])
    # definitions
    for it in items.values():
        d = defs.get((it['db'].lower(), it['schema'].lower(), it['table'].lower(), it['index'].lower()))
        ok, why = scriptable(d)
        it['create'] = create_sql(d, online=False) if ok else None
        it['defnote'] = '' if ok else why
        decisions.append(it)

    # ---- merges (a merge candidate widens the keep index; the covered index is then disabled)
    merges = []
    seen_m = set()
    for r in overlap:
        rec = r.get('Recommendation') or ''
        if not rec.startswith('Merge candidate'): continue
        k = ident(r)
        if k in seen_m or k in items: continue
        seen_m.add(k)
        why = excluded(r['DatabaseName'], r['SchemaName'], r['TableName'], r['CandidateIndex'])
        kd = defs.get((r['DatabaseName'].lower(), r['SchemaName'].lower(), r['TableName'].lower(), r['KeepIndex'].lower()))
        ok, w = scriptable(kd)
        add = [c.strip() for c in (r.get('ColumnsToAdd') or '').split(',') if c.strip()]
        if why: notscripted.append((r['DatabaseName'], r['SchemaName'], r['TableName'], r['CandidateIndex'], 'merge into ' + r['KeepIndex'], why)); continue
        if not ok: notscripted.append((r['DatabaseName'], r['SchemaName'], r['TableName'], r['CandidateIndex'], 'merge into ' + r['KeepIndex'], 'keep index: ' + w)); continue
        if not add: continue
        merges.append(dict(db=r['DatabaseName'], schema=r['SchemaName'], table=r['TableName'], index=r['CandidateIndex'], keep=r['KeepIndex'],
                           new_sql=create_sql(kd, extra=add, drop_existing=True, online=online), old_sql=create_sql(kd, drop_existing=True, online=online), add=add, tier=2))

    # ---- batches
    items_l = sorted(decisions, key=lambda x: (x['tier'], -x['writes'], -x['size']))
    batches = []
    for tier in (1, 2, 3):
        t_items = [x for x in items_l if x['tier'] == tier]
        for n in range(0, len(t_items), a.batch_size):
            chunk = t_items[n:n + a.batch_size]
            batches.append((f'Batch-T{tier}-{n // a.batch_size + 1:02d}', tier, chunk))
    written = []
    def w(name, text):
        with open(os.path.join(out, name), 'w', encoding='utf-8', newline='\r\n') as fh: fh.write(text)
        written.append(name)
    for bid, tier, chunk in batches:
        w(f'{bid}-DISABLE.sql', disable_script(a.server, bid, tier, chunk, online))
        w(f'{bid}-RESTORE.sql', restore_script(a.server, bid, chunk, online))
        dropable = [x for x in chunk if x['create']]
        for x in chunk:
            if not x['create']: notscripted.append((x['db'], x['schema'], x['table'], x['index'], f'{bid} DROP', x['defnote'] + ': it is disabled by the batch but no DROP is scripted (nothing could recreate it)'))
        if dropable: w(f'{bid}-DROP.sql', drop_script(a.server, bid, dropable))
    if merges:
        for n in range(0, len(merges), a.batch_size):
            chunk = merges[n:n + a.batch_size]; bid = f'Merge-{n // a.batch_size + 1:02d}'
            w(f'{bid}.sql', merge_script(a.server, bid, chunk, False)); w(f'{bid}-RESTORE.sql', merge_script(a.server, bid, chunk, True))

    # ---- create proposals (validated by Query Store history, not already covered)
    creates = []
    mq = R.rows('Index_Missing_QS') or []
    wc = R.rows('Index_Write_Cost') or []
    wcost = {}
    for r in wc:
        k = (r['DatabaseName'].lower(), r['SchemaName'].lower(), r['TableName'].lower())
        wcost[k] = wcost.get(k, 0) + (num(r.get('Leaf_Modifications')) or 0)
    prop = {}
    for r in mq:
        if not r.get('EqualityColumns') and not r.get('InequalityColumns'): continue
        k = (r['DatabaseName'], r['SchemaName'], r['TableName'], r.get('EqualityColumns', ''), r.get('InequalityColumns', ''), r.get('IncludeColumns', ''))
        p = prop.setdefault(k, dict(ms=0.0, impact=0.0, ex=0.0, existing=r.get('ExistingIndexWithSameLead', '')))
        p['ms'] = max(p['ms'], num(r.get('Total_Duration_Ms')) or 0); p['impact'] = max(p['impact'], num(r.get('Impact')) or 0); p['ex'] = max(p['ex'], num(r.get('Executions')) or 0)
    for (db, s, t, eq, ineq, inc), p in sorted(prop.items(), key=lambda kv: -kv[1]['ms']):
        if p['ms'] < a.min_create_ms: continue
        if (db.lower(), s.lower(), t.lower()) in cdc: notscripted.append((db, s, t, f'new index on ({eq})', 'create proposal', 'the table uses change data capture, change tracking or replication')); continue
        if p['existing']: notscripted.append((db, s, t, f'new index on ({eq})', 'create proposal', f"an index already starts with the first equality column ({p['existing']}): widen it instead of adding one")); continue
        keycols = [c.strip() for c in (eq.split(',') if eq else [])] + [c.strip() for c in (ineq.split(',') if ineq else [])]
        keycols = [c for c in keycols if c]
        inccols = [c.strip() for c in (inc.split(',') if inc else []) if c.strip() and c.strip() not in keycols]
        name = ('IX_' + t + '_' + '_'.join(re.sub(r'\W', '', c) for c in keycols))[:110] + '_audit'
        sql = f"CREATE NONCLUSTERED INDEX {q(name)} ON {q(s)}.{q(t)} ({', '.join(q(c) for c in keycols)})" + (f" INCLUDE ({', '.join(q(c) for c in inccols)})" if inccols else '') + (' WITH (ONLINE = ON)' if online else '')
        mods = wcost.get((db.lower(), s.lower(), t.lower()))
        note = (f"The table's indexes have maintained about {mods:,.0f} rows since the restart; a new index adds roughly that maintenance again." + (' HIGH-WRITE TABLE: measure before and after.' if mods and mods >= 1_000_000 else '')) if mods is not None else 'No write-cost figure for this table (run -DeepScan for Index_Write_Cost).'
        note += f" Evidence: {p['ex']:,.0f} executions, {p['ms'] / 1000:,.0f} s total in Query Store, optimizer impact {p['impact']:.0f}%."
        creates.append(dict(db=db, schema=s, table=t, name=name, lead=', '.join(keycols), sql=sql, note=note))
    if creates: w('Create-Proposals.sql', create_script(a.server, creates))

    # ---- statistics
    st_items = []
    sti = {key3(r): r for r in (R.rows('Stats_Table_Detail') or [])}
    asc = {key3(r) for r in (R.rows('Stats_Index_Detail') or []) if truthy(r.get('AscendingKeyRisk'))}
    for k, r in sti.items():
        rows = num(r.get('Table_Rows')) or 0; pm = num(r.get('Max_Pct_Modified')) or 0; days = num(r.get('OldestUpdate_DaysAgo')) or 0; ch = num(r.get('Max_Row_Changes')) or 0; sm = num(r.get('Min_Sample_Pct'))
        reasons = []
        if pm >= 10: reasons.append(f'{pm:.0f}% of the rows changed since the last update')
        if k in asc: reasons.append('a date or identity-led index at risk of a stale histogram')
        if days >= 30 and ch > 0: reasons.append(f'oldest statistic is {days:.0f} days old and rows have changed')
        if sm is not None and sm < 5 and rows >= 1_000_000 and ch > 0: reasons.append(f'lowest sample rate {sm:.1f}%')
        if reasons: st_items.append(dict(db=r['DatabaseName'], schema=r['SchemaName'], table=r['TableName'], opt='FULLSCAN' if rows < 10_000_000 else 'SAMPLE 25 PERCENT', reason='; '.join(reasons), pm=pm))
    st_items.sort(key=lambda x: -x['pm'])
    if st_items: w('Stats-Update.sql', stats_script(a.server, st_items))

    # ---- maintenance, application hand-off, decisions
    excl = ['-' + f"{x['db']}.{x['schema']}.{x['table']}.{x['index']}" for x in decisions] + ['-' + f"{m['db']}.{m['schema']}.{m['table']}.{m['index']}" for m in merges]
    hist = R.rows('Index_Maintenance_History')
    md = ['# Index maintenance: suggestions for this server', '',
          'Generated with the fix scripts. Nothing here changes a job; it is for the person who owns the maintenance job.', '',
          '## Do not let maintenance re-enable what a batch disabled', '',
          'A REBUILD of a disabled index re-enables it. If the maintenance job is the Ola Hallengren `IndexOptimize` job, add the indexes below to its `@Indexes` parameter as exclusions (a leading minus). Ola\'s syntax is `ALL_INDEXES, -Database.Schema.Table.Index`:', '']
    md.append('```' if excl else '(no indexes are being disabled)')
    if excl: md += ['ALL_INDEXES, ' + ', '.join(excl), '```']
    md += ['', 'Remove an index from this list when it is restored (or dropped).', '', '## What the log shows', '']
    if hist is None: md.append('The Index_Maintenance_History check was not part of this run.')
    elif not hist: md.append('No Ola Hallengren CommandLog table was found on this server, so there is no record of what index maintenance does. Maintenance done by SQL Server maintenance plans or custom jobs does not name the index in its history.')
    else:
        top = sorted(hist, key=lambda r: -(num(r.get('TotalDuration_Sec')) or 0))[:8]
        md.append(f'{len(hist)} index/action combination(s) in the log over the last {hist[0].get("WindowDays", "90")} days. Most time spent:')
        for r in top: md.append(f"- {r['DatabaseName']}.{r['SchemaName']}.{r['ObjectName']}.{r['IndexName']}: {r['Action']}, {r['Runs']} run(s), {num(r['TotalDuration_Sec']) or 0:,.0f} s in total, {r['FailedRuns']} failed")
        disabled_names = {x['index'].lower() for x in decisions}
        hit = [r for r in hist if (r.get('IndexName') or '').lower() in disabled_names]
        if hit: md.append(f'\n{len(hit)} of those are indexes in a disable batch: the exclusion list above matters.')
    ps = R.rows('Index_Physical_Stats')
    if ps:
        low = [r for r in ps if (num(r.get('AvgPageSpaceUsed_Pct')) or 100) < 70]
        fw = [r for r in ps if (num(r.get('ForwardedRecords')) or 0) >= 10000]
        md += ['', '## From the page-level scan', '', f'- {len(low)} index(es) with page density under 70%: a rebuild reclaims space; fragmentation alone is a weak reason on SSD or a busy SAN.',
               f'- {len(fw)} heap(s) with 10,000 or more forwarded rows: a heap rebuild (ALTER TABLE ... REBUILD) removes the forwarding pointers.']
    md += ['', '## Settings worth checking', '',
           '- Skip small indexes: `@MinNumberOfPages = 1000` (the default) is sensible; below that, fragmentation does not matter.',
           '- Thresholds: reorganize at 5-30% and rebuild above 30% are the usual defaults; on flash storage many sites rebuild only on low page density.',
           '- Update statistics with the index job: `@UpdateStatistics = \'ALL\'` and `@OnlyModifiedStatistics = \'Y\'`, so a job does not spend its window on tables nothing changed in.',
           f'- Rebuild online: {"yes, this edition supports ONLINE = ON" + (" and RESUMABLE" if (cap.get("ResumableRebuild") or "").startswith("Yes") else "") + " (use @Indexes with care: a resumable rebuild holds a lock-free state until it finishes)" if online else "no: this edition cannot rebuild online, so each rebuild locks its table; keep the job in the quiet window"}.',
           '- Fill factor: see Index_Fill_Factor and Index_Page_Splits before lowering it; a lower fill factor only helps indexes that actually split.']
    w('Maintenance-Suggestions.md', '\n'.join(md) + '\n')

    ax = [('DISABLE (and later remove)', x['db'], x['schema'], x['table'], x['index'], 'Remove or disable this index in the application too, if it owns the schema.') for x in decisions]
    ax += [('MERGE: widen', m['db'], m['schema'], m['table'], m['keep'], 'Add INCLUDE column(s) ' + ', '.join(m['add']) + ' to this index in the application') for m in merges]
    ax += [('MERGE: remove', m['db'], m['schema'], m['table'], m['index'], 'Remove this index in the application') for m in merges]
    ax += [('CREATE', c['db'], c['schema'], c['table'], c['name'], 'Add this index in the application if it owns the table') for c in creates]
    with open(os.path.join(out, 'Application-Handoff.csv'), 'w', newline='', encoding='utf-8') as fh:
        wr = csv.writer(fh); wr.writerow(['Action', 'Database', 'Schema', 'Table', 'Index', 'Note']); wr.writerows(ax)
    written.append('Application-Handoff.csv')
    with open(os.path.join(out, 'Index-Review-Decisions.csv'), 'w', newline='', encoding='utf-8') as fh:
        wr = csv.writer(fh); wr.writerow(['Tier', 'Database', 'Schema', 'Table', 'Index', 'CoveredBy', 'ReadsAtAudit', 'WritesAtAudit', 'Size_MB', 'Reason', 'DefinitionCaptured'])
        for x in items_l: wr.writerow([x['tier'], x['db'], x['schema'], x['table'], x['index'], x.get('keep') or '', x['reads'], x['writes'], f"{x['size']:.2f}", x['reason'], 'yes' if x['create'] else 'no: ' + x['defnote']])
        for m in merges: wr.writerow(['merge', m['db'], m['schema'], m['table'], m['index'], m['keep'], '', '', '', 'merge: add ' + ', '.join(m['add']) + ' to ' + m['keep'], 'yes'])
    written.append('Index-Review-Decisions.csv')
    with open(os.path.join(out, 'Not-Scripted.csv'), 'w', newline='', encoding='utf-8') as fh:
        wr = csv.writer(fh); wr.writerow(['Database', 'Schema', 'Table', 'Index', 'Finding', 'WhyNotScripted']); wr.writerows(notscripted)
    written.append('Not-Scripted.csv')

    # ---- README
    up = (unused[0].get('UptimeDays') if unused else None) or (overlap[0].get('UptimeDays') if overlap else '?')
    cnt = {t: sum(1 for x in decisions if x['tier'] == t) for t in (1, 2, 3)}
    rd = [f'# Index fix scripts: {a.server}', '', f'Generated {dt.datetime.now():%Y-%m-%d %H:%M} from the audit run in `{a.run}` (server up {up} days when audited).', '',
          '**These are script files. Nothing was run, and nothing here runs by itself.** Every script reports only until `@Execute` is set to 1, checks each index again at run time, and returns a result set of what it did or why it skipped.', '',
          '## Order of work', '',
          '1. Read `Index-Review-Decisions.csv` (every index considered and why) and `Not-Scripted.csv` (what was left out and why). Decide with the application owner; if an application owns the schema, also read `Application-Handoff.csv`.',
          '2. `Stats-Update.sql` first if it is here: stale statistics are a common reason an index looks unused or a plan looks wrong.',
          '3. Disable by tier, one batch at a time: `Batch-T1-01-DISABLE.sql` dry run (`@Execute = 0`), read every SKIPPED row, then `@Execute = 1`. Re-run the audit afterwards (and the batch, integration and reporting jobs) and compare the two runs.',
          '4. Wait out the rollback window of the tier (below). If anything regressed, run that batch\'s `-RESTORE.sql`.',
          '5. Only for indexes approved for removal: `Batch-T<n>-<nn>-DROP.sql` with `@ApprovedBy` set. If an application owns the schema, remove them there too.',
          '6. Merges (`Merge-nn.sql`) and new indexes (`Create-Proposals.sql`) are separate changes: one at a time, measured before and after.',
          '7. Put the exclusion list from `Maintenance-Suggestions.md` into the index-maintenance job BEFORE step 3, or a rebuild will re-enable what you disabled.', '',
          '## What was generated', '', '| Tier | Meaning | Indexes | Rollback window |', '|---|---|---|---|']
    for t in (1, 2, 3): rd.append(f'| {t} | {TIER_RULES[t][0]} | {cnt[t]} | {TIER_RULES[t][2]} |')
    rd += ['', f'- {len(batches)} DISABLE / RESTORE batch(es) of at most {a.batch_size} indexes; {sum(1 for _, _, c in batches if any(x["create"] for x in c))} with a DROP script.',
           f'- {len(merges)} merge(s). {len(creates)} create proposal(s) (queries over {a.min_create_ms / 1000:,.0f} s in Query Store, no index already starting with the same column). {len(st_items)} table(s) for a statistics update.',
           f'- {len(notscripted)} item(s) left out: see `Not-Scripted.csv`.', '',
           '## Rules built into the scripts', '',
           '- Never scripted: primary keys, unique indexes and constraints, clustered indexes, an index a foreign key references, an index a Query Store forced plan uses, a table with change data capture, change tracking or replication, and an index whose usage window is too short (confidence Low).',
           '- A disable batch re-checks each index at run time and skips it if it was read since the audit, if its covering index is gone or disabled, or if anything above has changed.',
           '- DROP only drops an index that is already disabled, and only with `@ApprovedBy`. An index is only DROP-scripted when its exact definition was captured (`Index_Definitions`), so RESTORE can recreate it.',
           f'- Rebuilds {"use ONLINE = ON" if online else "are NOT online on this edition: the table is locked while each index rebuilds"}.', '',
           '## Caveats', '',
           '- Usage counters restart with the server. "No reads" means no reads since then; quarter-end, year-end and yearly jobs may not have run. The tier tells you how long the window was, never that an index is safe to remove.',
           '- An application that owns the schema can recreate an index removed only in SQL Server. `Application-Handoff.csv` lists what to change there.',
           '- The audit checked the indexes it could see (large tables, the largest indexes per database): an index it did not list is neither a candidate nor protected by this analysis.',
           '- Scripts are plain T-SQL with no GO and no objects created in your databases (temporary tables only). Test on a copy of the database first.']
    w('README.md', '\n'.join(rd) + '\n')
    print(f'Wrote {len(written)} file(s) to {out}')
    print(f'  {sum(cnt.values())} index(es) in {len(batches)} batch(es) (tier 1: {cnt[1]}, tier 2: {cnt[2]}, tier 3: {cnt[3]}); {len(merges)} merge(s); {len(creates)} create proposal(s); {len(st_items)} statistics table(s); {len(notscripted)} left out.')

if __name__ == '__main__': main()
