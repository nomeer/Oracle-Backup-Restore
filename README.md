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

## Notes

- **Standard Edition:** RMAN cannot run channels in parallel (`RMAN-06908` / `RMAN-06909`). Two channels still work; they just run one after the other.
- Tags in the scripts (`L0_MIG`, `L1C_MIG`, `L1C_FINAL`, ...) are examples. RMAN tags are not unique, so use new ones for each migration to find pieces easily with `LIST BACKUP TAG ...`.
- Never commit RMAN logs or backup pieces; `.gitignore` already excludes them.

## License

MIT, see [LICENSE](LICENSE).
