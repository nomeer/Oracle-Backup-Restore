# Oracle RMAN Backup Automation (Windows)

Windows batch scripts that automate Oracle backups with RMAN and Task Scheduler: weekly full,
daily cumulative incremental, frequent archive log backups, an optional off-server copy,
maintenance, validation, and a monitoring check that alerts when something has not succeeded recently.

> **Status: not tested end to end.** These scripts were written without access to a live server.
> Test them by hand in the order below on a quiet system before scheduling anything, and remove this
> notice once you have verified them in your environment.

## Schedule (server local time)

| Job | When |
|---|---|
| FULL (level 0) | Sunday 03:00 |
| INCR (cumulative level 1) | Monday-Saturday 02:00 |
| ARCH (archive log backup) | every 30 minutes (at :10 and :40) |
| COPY (offsite copy) | every 30 minutes (at :25 and :55), only if `OFFSITE_DIR` is set |
| MAINT | daily 05:30 (report only until `ENABLE_DELETE=1`) |
| VALIDATE | Sunday 07:00 |
| CHECK | hourly |

## Files

| File | Purpose |
|---|---|
| `backup_config.example.cmd` | All settings. Copy to `backup_config.cmd` (git-ignored) and edit the copy. |
| `rman_backup.cmd` | Main script; takes the job name as a parameter. |
| `create_scheduled_tasks.cmd` | Creates the Task Scheduler tasks (`REMOVE` deletes them). |

## Before you start: decisions and permissions

1. **`BACKUP_DIR`**: a folder on a drive that is *not* the datafile or recovery area drive. The **Oracle service account** (the account the `OracleService...` service runs under, not the scheduler account) needs write access. Size it from your own change rate: a weekly full, daily cumulative incrementals and archive logs for the whole retention window.
2. **Scheduler account**: it must be able to connect `/ as sysdba`, i.e. be a member of the local group `ORA_DBA`. `SYSTEM` is normally already a member. If a test log shows `ORA-01031`, run `net localgroup ORA_DBA <account> /add`, or set `TASK_USER` to the account that runs the Oracle service.
3. **Existing jobs**: check Task Scheduler for other backup jobs and disable them so they do not overlap with these.
4. **ARCHIVELOG mode**: the database must be in it.
5. **A single copy is not a backup plan.** Set `OFFSITE_DIR`, otherwise the 30-minute loss limit only holds while the server itself survives.

## Install

1. Copy this folder to `C:\OracleBackup` (or edit the paths in the config).
2. `copy backup_config.example.cmd backup_config.cmd`, then edit `backup_config.cmd`: `ORACLE_SID`, `ORACLE_HOME`, `BACKUP_DIR`, `OFFSITE_DIR`, SMTP settings.
3. In an **Administrator** command prompt in the folder, run these **in order**:

   ```bat
   rman_backup.cmd SETUP
   rman_backup.cmd ARCH
   rman_backup.cmd INCR
   rman_backup.cmd FULL
   rman_backup.cmd VALIDATE
   rman_backup.cmd MAINT
   rman_backup.cmd CHECK
   ```

   After each run read the newest file in the logs folder and confirm the backup files appeared in `BACKUP_DIR`. Do not continue if a run fails.
4. Only then run `create_scheduled_tasks.cmd`.
5. Test one task: `schtasks /Run /TN "OraBackup\ARCH"` and read the log.

## What SETUP changes

`SETUP` changes the persistent RMAN configuration:

- Retention policy: recovery window of `RETENTION_DAYS` days.
- Control file autobackup ON, written to `BACKUP_DIR` (`CTL_AUTO_%F`).

The retention policy on an existing system is often still the default (`REDUNDANCY 1`). With that
default, `DELETE OBSOLETE` would remove every backup except the newest one. That is why
`ENABLE_DELETE` is `0` until `SETUP` has been run and checked:

```
rman target /
SHOW RETENTION POLICY;
```

## Deleting (`ENABLE_DELETE`)

With `ENABLE_DELETE=0` the MAINT job only crosschecks and **reports** obsolete backups. Read the report
in the MAINT log during a pilot week, decide whether you want those backups removed, then set
`ENABLE_DELETE=1`. When enabled, MAINT deletes expired backups, expired archive log records, obsolete
backups (outside the recovery window), and archive logs older than `ARCH_KEEP_DAYS` that have already
been backed up at least once.

## How the 30-minute limit works

The ARCH job forces a log switch and backs up the new archive logs, so at most about 30 minutes of
changes exist only in the online redo logs. This does **not** protect against losing the whole server
unless `OFFSITE_DIR` is set and the COPY job is succeeding. COPY (robocopy, never deletes) skips while
FULL or INCR is running and catches up afterwards.

## Alerts

Every failure, skipped job or warning is written to the Windows Application event log: source
`OracleBackupAuto`, event ID `901`. Set `SMTP_SERVER` in the config to also send mail. The CHECK job
alerts when a job has not succeeded recently, and says "no successful run recorded yet" until each job
has run once.

Other warnings: free space below the minimum (the job is not started), recovery area above
`FRA_ALERT_PCT` percent, corrupt blocks after VALIDATE, missing backup pieces. The first MAINT run may warn
about missing archive logs or old backup pieces that were deleted earlier; `ENABLE_DELETE=1` removes those
stale records.

## Restore

Copy the backup files to the target, then:

```
rman target /
SET DBID <dbid>;
RESTORE CONTROLFILE FROM '<newest CTL_AUTO_ file>';
ALTER DATABASE MOUNT;
CATALOG START WITH '<backup folder>\' NOPROMPT;
RESTORE DATABASE;
RECOVER DATABASE;
```

`RECOVER DATABASE` normally ends with `RMAN-06054` when the last available archive log has been applied;
see the companion `oracle-rman-migration` scripts for details. Then open with `ALTER DATABASE OPEN RESETLOGS;`.
**Practice a restore at least once** while the pilot week runs.

# Oracle RMAN Migration Scripts (Windows)

RMAN scripts for moving an Oracle database to a new server with minimal downtime:
one full backup, any number of cumulative incrementals while the source stays online, a final
incremental at cutover, then restore and recover on the target. Includes a comparison script
to prove the restored database matches the source.

Written and used on Windows with Oracle 12.2 (backup pieces in `D:\rman_backup`); adjust paths and
tags for your environment.

## Scripts

| File | Run on | Purpose |
|---|---|---|
| `01_level0_backup.rman` | Source | Level 0 database backup, control file, SPFILE, archived logs. Also configures control file autobackup. |
| `02_level1_cumulative_backup.rman` | Source | Cumulative level 1 + archived logs + control file. Repeat as often as needed. |
| `03_level1_final_cutover.rman` | Source | Final cumulative level 1 after application activity has stopped. |
| `04_restore_recover.rman` | Target | `RESTORE DATABASE; RECOVER DATABASE;` |
| `compare_counts.sql` | Both | Row counts, segment sizes and object counts for source-vs-restored comparison. |

## Workflow

1. **Source, once:** `01_level0_backup`. The source database must be in `ARCHIVELOG` mode.
2. **Copy** the contents of `D:\rman_backup` to the target (it takes a while for a large database; the level 0 is the bulk).
3. **Source, repeatedly:** `02_level1_cumulative_backup`, then copy only the new pieces. Because the incrementals are *cumulative*, only the latest one is needed at restore time.
4. **Cutover:** stop the application, run `03_level1_final_cutover`, copy the new pieces.
5. **Target:** prepare the instance (see below), then run `04_restore_recover`.
6. **Open:** `ALTER DATABASE OPEN RESETLOGS;`
7. **Verify:** run `compare_counts.sql` on both sides and diff the output files.

Run any RMAN script like this:

```bat
rman target / cmdfile=D:\rman_backup\01_level0_backup.rman log=D:\rman_backup\level0_run.log
```

### Preparing the target (not covered by the scripts)

Roughly: install the same Oracle version, create the instance/service with the same SID, restore the
SPFILE and control file from the autobackup, start the instance `MOUNT`, and catalog the copied pieces
with `CATALOG START WITH 'D:\rman_backup\';`. Test this part on a scratch server first.

## The expected `RMAN-06054` at the end of recovery

When `RECOVER DATABASE` has applied every archived log that exists in the backups, RMAN stops with:

```
RMAN-03002: failure of recover command ...
RMAN-06054: media recovery requesting unknown archived log for thread 1 with sequence N ...
```

This is normal when restoring on another host: it means "no further logs are available", and the
database can be opened with `RESETLOGS`. To finish without the error, recover only up to that sequence:

```
RECOVER DATABASE UNTIL SEQUENCE N THREAD 1;
```

Check that N is the sequence **after** the last log you backed up in `03_level1_final_cutover`.

## Comparing source and restored database

```bat
sqlplus / as sysdba @compare_counts.sql PROD D:\
sqlplus / as sysdba @compare_counts.sql RESTORED D:\
fc /N D:\rowcounts_PROD.txt D:\rowcounts_RESTORED.txt
fc /N D:\segsizes_PROD.txt  D:\segsizes_RESTORED.txt
fc /N D:\objcounts_PROD.txt D:\objcounts_RESTORED.txt
```

The output directory argument needs a trailing backslash. The row-count query runs `COUNT(*)` on every
table, so run it in a quiet period on large databases. Expect differences only for objects the
application changed after cutover (there should be none) and invalid-object counts that recompile
after open (run `utlrp.sql` and compare again).

## Monitoring and checking

While a backup or restore runs (SQL*Plus):

```sql
SELECT sid, ROUND(sofar/totalwork*100,1) pct_done, time_remaining
FROM v$session_longops
WHERE opname LIKE 'RMAN%' AND totalwork > 0 AND sofar <> totalwork;
```

Checking the backups (RMAN):

```
LIST BACKUP SUMMARY;
CROSSCHECK BACKUP;
RESTORE DATABASE VALIDATE;     # reads the pieces and confirms they are restorable, restores nothing
```

Current SCN of the source (to note at cutover): `SELECT current_scn FROM v$database;`





## Limits to know

- Standard Edition has no block change tracking: every incremental reads all datafiles. Keep the INCR job in a quiet window.
- No compression and no parallel channels are used.
- Free space is checked only for local drive letters, not for UNC paths.
- Only the database, archive logs, SPFILE and control file are backed up. The Oracle home, `listener.ora`, `tnsnames.ora` and `sqlnet.ora` are **not**; copy those files when the configuration changes.
- **Standard Edition:** RMAN cannot run channels in parallel (`RMAN-06908` / `RMAN-06909`). Two channels still work; they just run one after the other.
- Tags in the scripts (`L0_MIG`, `L1C_MIG`, `L1C_FINAL`, ...) are examples. RMAN tags are not unique, so use new ones for each migration to find pieces easily with `LIST BACKUP TAG ...`.
- Never commit RMAN logs or backup pieces; `.gitignore` already excludes them.
## License

MIT, see [LICENSE](LICENSE).
