@echo off
REM ==========================================================================
REM  backup_config.example.cmd  -  settings for rman_backup.cmd
REM  Copy this file to backup_config.cmd (git-ignored) and edit THE COPY.
REM  Paths: no trailing backslash, no spaces if possible.
REM ==========================================================================

REM ---- Oracle -------------------------------------------------------------
REM Example homes:  C:\Oracle\product\12.2.0\dbhome_1   or   C:\Oracle\product\19.0.0
set "ORACLE_SID=ORCL"
set "ORACLE_HOME=C:\Oracle\product\19.0.0"
set "TNS_ADMIN=%ORACLE_HOME%\network\admin"

REM ---- Locations ----------------------------------------------------------
REM BACKUP_DIR must already exist and the ORACLE SERVICE ACCOUNT needs write
REM access to it (the database server process writes the backup files).
REM Do NOT use the drive that holds the datafiles or the recovery area.
set "BACKUP_DIR=E:\OracleBackup\ORCL"

REM Optional second copy off the server (UNC path or other volume). Leave empty
REM to disable the COPY job. Needed if you want the 30-minute loss limit to
REM survive a server loss.
set "OFFSITE_DIR="

set "LOG_DIR=C:\OracleBackup\logs"
set "LOCK_DIR=C:\OracleBackup\locks"
set "STATUS_DIR=C:\OracleBackup\status"

REM ---- Retention ----------------------------------------------------------
REM RETENTION_DAYS is applied once by:  rman_backup.cmd SETUP
set "RETENTION_DAYS=14"
REM Archive logs stay on disk this many days (and only if already backed up).
set "ARCH_KEEP_DAYS=2"
REM 0 = maintenance only REPORTS what is obsolete (safe first week).
REM 1 = maintenance also DELETES expired/obsolete backups and old archive logs.
set "ENABLE_DELETE=0"

REM ---- Safety thresholds --------------------------------------------------
set "MIN_FREE_GB_FULL=350"
set "MIN_FREE_GB_INCR=50"
set "MIN_FREE_GB_ARCH=20"
set "FRA_ALERT_PCT=85"
set "STALE_LOCK_HOURS=12"

REM ---- Monitoring (mode CHECK): alert if the last success is older than ----
set "MAX_AGE_ARCH_H=2"
set "MAX_AGE_DATA_H=26"
set "MAX_AGE_FULL_H=170"
set "MAX_AGE_COPY_H=3"

REM ---- Log retention (days) -----------------------------------------------
set "LOG_KEEP_DAYS=90"
set "LOG_KEEP_DAYS_SHORT=14"

REM ---- Alerts -------------------------------------------------------------
REM Alerts are always written to the Windows Application event log
REM (source OracleBackupAuto, event ID 901). Set SMTP_SERVER to also send mail.
set "SMTP_SERVER="
set "MAIL_FROM=oracle-backup@yourcompany.com"
set "MAIL_TO=dba@yourcompany.com"

REM ---- Scheduled tasks (create_scheduled_tasks.cmd) -----------------------
REM SYSTEM needs no password. Otherwise use DOMAIN\account (asks for password).
set "TASK_USER=SYSTEM"
