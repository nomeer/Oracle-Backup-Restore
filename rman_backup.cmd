@echo off
REM ==========================================================================
REM  rman_backup.cmd  -  Oracle RMAN backup automation for Windows
REM
REM  Usage:  rman_backup.cmd  FULL ^| INCR ^| ARCH ^| VALIDATE ^| MAINT ^| COPY ^| CHECK ^| SETUP
REM
REM    FULL      level 0 backup + archive logs + control file + spfile
REM    INCR      cumulative level 1 + archive logs + control file + spfile
REM    ARCH      archive log backup (forces a log switch first)
REM    VALIDATE  crosscheck + RESTORE DATABASE VALIDATE + corruption check
REM    MAINT     crosscheck + report obsolete (+ delete if ENABLE_DELETE=1)
REM    COPY      robocopy of BACKUP_DIR to OFFSITE_DIR (never deletes)
REM    CHECK     alerts if a job has not succeeded recently
REM    SETUP     one-time RMAN configuration (retention, control file autobackup)
REM ==========================================================================
setlocal EnableExtensions

set "MODE="
for %%m in (FULL INCR ARCH VALIDATE MAINT COPY CHECK SETUP) do if /i "%~1"=="%%m" set "MODE=%%m"
if not defined MODE goto :usage

if not exist "%~dp0backup_config.cmd" (
  echo backup_config.cmd not found. Copy backup_config.example.cmd to backup_config.cmd and edit it.
  exit /b 1
)
call "%~dp0backup_config.cmd"
set "PATH=%ORACLE_HOME%\bin;%PATH%"
set "NLS_LANG=AMERICAN_AMERICA.WE8MSWIN1252"
set "NLS_DATE_FORMAT=YYYY-MM-DD HH24:MI:SS"

if not exist "%LOG_DIR%" mkdir "%LOG_DIR%"
if not exist "%LOCK_DIR%" mkdir "%LOCK_DIR%"
if not exist "%STATUS_DIR%" mkdir "%STATUS_DIR%"

for /f %%i in ('powershell -NoProfile -Command "Get-Date -Format yyyyMMdd_HHmmss"') do set "TS=%%i"
set "LOG=%LOG_DIR%\%MODE%_%TS%.log"
set "CMDFILE=%LOG_DIR%\%MODE%_%TS%.rman"
set "RC=0"
call :log "START %MODE% on %COMPUTERNAME% SID %ORACLE_SID%"

if "%MODE%"=="CHECK" goto :do_check

REM ---- basic pre-flight ----------------------------------------------------
if not exist "%ORACLE_HOME%\bin\rman.exe" (
  call :alert ERROR "rman.exe not found - check ORACLE_HOME in backup_config.cmd"
  set "RC=1"
  goto :end_nolock
)
if not exist "%BACKUP_DIR%\" (
  call :alert ERROR "BACKUP_DIR does not exist or is not reachable"
  set "RC=1"
  goto :end_nolock
)

REM ---- overlap protection --------------------------------------------------
set "CONFLICTS=NONE"
if "%MODE%"=="FULL"     set "CONFLICTS=FULL INCR MAINT VALIDATE"
if "%MODE%"=="INCR"     set "CONFLICTS=FULL INCR MAINT VALIDATE"
if "%MODE%"=="MAINT"    set "CONFLICTS=FULL INCR MAINT VALIDATE"
if "%MODE%"=="VALIDATE" set "CONFLICTS=FULL INCR MAINT VALIDATE"
if "%MODE%"=="COPY"     set "CONFLICTS=FULL INCR MAINT COPY"
if "%MODE%"=="ARCH"     set "CONFLICTS=ARCH"

set "BUSY="
for %%c in (%CONFLICTS%) do (
  call :is_live_lock "%LOCK_DIR%\%%c.lock"
  if not errorlevel 1 set "BUSY=%%c"
)
if defined BUSY (
  call :log "SKIPPED - %BUSY% is still running"
  call :alert WARNING "%MODE% skipped because %BUSY% is still running"
  set "RC=2"
  goto :end_nolock
)
> "%LOCK_DIR%\%MODE%.lock" echo %TS%

REM ---- mode specific checks ------------------------------------------------
if "%MODE%"=="FULL" call :check_free %MIN_FREE_GB_FULL%
if "%MODE%"=="INCR" call :check_free %MIN_FREE_GB_INCR%
if "%MODE%"=="ARCH" call :check_free %MIN_FREE_GB_ARCH%
if not "%RC%"=="0" goto :finish

if not "%MODE%"=="COPY" call :db_check
if not "%RC%"=="0" goto :finish

if "%MODE%"=="COPY" goto :do_copy

REM ---- run RMAN ------------------------------------------------------------
call :gen_%MODE%
call :log "Running RMAN with %CMDFILE%"
rman target / cmdfile="%CMDFILE%" log="%LOG%" append
set "RC=%errorlevel%"

findstr /c:"RMAN-00569" /c:"ORA-" "%LOG%" >nul
if not errorlevel 1 set "RC=1"

if "%MODE%"=="MAINT" findstr /c:"validation failed" "%LOG%" >nul
if "%MODE%"=="MAINT" if not errorlevel 1 call :alert WARNING "MAINT crosscheck found missing backup pieces or archive logs - see %LOG%"
if "%MODE%"=="VALIDATE" findstr /c:"validation failed" "%LOG%" >nul
if "%MODE%"=="VALIDATE" if not errorlevel 1 call :alert WARNING "VALIDATE crosscheck found missing backup pieces - see %LOG%"

if "%RC%"=="0" if "%MODE%"=="VALIDATE" call :corruption_check
if "%RC%"=="0" if "%MODE%"=="ARCH" call :fra_check
if "%RC%"=="0" if "%MODE%"=="MAINT" call :fra_check
goto :finish

REM ==========================================================================
:do_copy
if not defined OFFSITE_DIR (
  call :log "OFFSITE_DIR is not set - nothing to copy"
  goto :finish
)
REM /E copies subfolders. No /MIR and no /PURGE: this job never deletes anything.
robocopy "%BACKUP_DIR%" "%OFFSITE_DIR%" /E /COPY:D /DCOPY:T /R:3 /W:10 /XJ /NP /LOG+:"%LOG%"
set "RC=%errorlevel%"
if %RC% LSS 8 set "RC=0"
goto :finish

REM ==========================================================================
:do_check
call :chk_file "%STATUS_DIR%\ARCH.ok" %MAX_AGE_ARCH_H% "Archive log backup"
call :chk_data
call :chk_file "%STATUS_DIR%\FULL.ok" %MAX_AGE_FULL_H% "Full backup"
call :chk_file "%STATUS_DIR%\VALIDATE.ok" %MAX_AGE_FULL_H% "Backup validation"
if defined OFFSITE_DIR call :chk_file "%STATUS_DIR%\COPY.ok" %MAX_AGE_COPY_H% "Offsite copy"
if "%RC%"=="0" del "%LOG%" 2>nul
exit /b %RC%

REM ==========================================================================
:finish
if "%RC%"=="0" (
  >"%STATUS_DIR%\%MODE%.ok" echo %TS%
  call :log "SUCCESS %MODE%"
  del "%CMDFILE%" 2>nul
) else (
  call :log "FAILED %MODE% exit code %RC%"
  call :alert ERROR "%MODE% FAILED on %COMPUTERNAME% - see %LOG%"
)
del "%LOCK_DIR%\%MODE%.lock" 2>nul

forfiles /p "%LOG_DIR%" /m ARCH_*.log  /d -%LOG_KEEP_DAYS_SHORT% /c "cmd /c del @path" >nul 2>&1
forfiles /p "%LOG_DIR%" /m COPY_*.log  /d -%LOG_KEEP_DAYS_SHORT% /c "cmd /c del @path" >nul 2>&1
forfiles /p "%LOG_DIR%" /m *.log       /d -%LOG_KEEP_DAYS%       /c "cmd /c del @path" >nul 2>&1
forfiles /p "%LOG_DIR%" /m *.rman      /d -%LOG_KEEP_DAYS%       /c "cmd /c del @path" >nul 2>&1

:end_nolock
exit /b %RC%

:usage
echo Usage: rman_backup.cmd FULL ^| INCR ^| ARCH ^| VALIDATE ^| MAINT ^| COPY ^| CHECK ^| SETUP
exit /b 1

REM ==========================================================================
REM  RMAN command file generators (written fresh for every run)
REM ==========================================================================
:gen_FULL
> "%CMDFILE%" echo RUN {
>>"%CMDFILE%" echo   BACKUP AS BACKUPSET INCREMENTAL LEVEL 0 DATABASE FORMAT '%BACKUP_DIR%\L0_%%d_%%T_%%U.bkp' TAG 'AUTO_L0';
>>"%CMDFILE%" echo   SQL 'ALTER SYSTEM ARCHIVE LOG CURRENT';
>>"%CMDFILE%" echo   BACKUP AS BACKUPSET ARCHIVELOG ALL NOT BACKED UP 1 TIMES FORMAT '%BACKUP_DIR%\ARC_%%d_%%T_%%U.bkp' TAG 'AUTO_ARCH';
>>"%CMDFILE%" echo   BACKUP SPFILE FORMAT '%BACKUP_DIR%\SPF_%%d_%%T_%%U.bkp' TAG 'AUTO_SPFILE';
>>"%CMDFILE%" echo   BACKUP CURRENT CONTROLFILE FORMAT '%BACKUP_DIR%\CTL_%%d_%%T_%%U.bkp' TAG 'AUTO_CTL';
>>"%CMDFILE%" echo }
exit /b 0

:gen_INCR
> "%CMDFILE%" echo RUN {
>>"%CMDFILE%" echo   BACKUP AS BACKUPSET INCREMENTAL LEVEL 1 CUMULATIVE DATABASE FORMAT '%BACKUP_DIR%\L1_%%d_%%T_%%U.bkp' TAG 'AUTO_L1C';
>>"%CMDFILE%" echo   SQL 'ALTER SYSTEM ARCHIVE LOG CURRENT';
>>"%CMDFILE%" echo   BACKUP AS BACKUPSET ARCHIVELOG ALL NOT BACKED UP 1 TIMES FORMAT '%BACKUP_DIR%\ARC_%%d_%%T_%%U.bkp' TAG 'AUTO_ARCH';
>>"%CMDFILE%" echo   BACKUP SPFILE FORMAT '%BACKUP_DIR%\SPF_%%d_%%T_%%U.bkp' TAG 'AUTO_SPFILE';
>>"%CMDFILE%" echo   BACKUP CURRENT CONTROLFILE FORMAT '%BACKUP_DIR%\CTL_%%d_%%T_%%U.bkp' TAG 'AUTO_CTL';
>>"%CMDFILE%" echo }
exit /b 0

:gen_ARCH
> "%CMDFILE%" echo RUN {
>>"%CMDFILE%" echo   SQL 'ALTER SYSTEM ARCHIVE LOG CURRENT';
>>"%CMDFILE%" echo   BACKUP AS BACKUPSET ARCHIVELOG ALL NOT BACKED UP 1 TIMES FORMAT '%BACKUP_DIR%\ARC_%%d_%%T_%%U.bkp' TAG 'AUTO_ARCH';
>>"%CMDFILE%" echo }
exit /b 0

:gen_VALIDATE
> "%CMDFILE%" echo CROSSCHECK BACKUP;
>>"%CMDFILE%" echo RESTORE DATABASE VALIDATE;
exit /b 0

:gen_MAINT
> "%CMDFILE%" echo CROSSCHECK BACKUP;
>>"%CMDFILE%" echo CROSSCHECK ARCHIVELOG ALL;
>>"%CMDFILE%" echo REPORT OBSOLETE;
if not "%ENABLE_DELETE%"=="1" exit /b 0
>>"%CMDFILE%" echo DELETE NOPROMPT EXPIRED BACKUP;
>>"%CMDFILE%" echo DELETE NOPROMPT EXPIRED ARCHIVELOG ALL;
>>"%CMDFILE%" echo DELETE NOPROMPT OBSOLETE;
>>"%CMDFILE%" echo DELETE NOPROMPT ARCHIVELOG UNTIL TIME 'SYSDATE-%ARCH_KEEP_DAYS%' BACKED UP 1 TIMES TO DEVICE TYPE DISK;
exit /b 0

:gen_SETUP
> "%CMDFILE%" echo CONFIGURE RETENTION POLICY TO RECOVERY WINDOW OF %RETENTION_DAYS% DAYS;
>>"%CMDFILE%" echo CONFIGURE CONTROLFILE AUTOBACKUP ON;
>>"%CMDFILE%" echo CONFIGURE CONTROLFILE AUTOBACKUP FORMAT FOR DEVICE TYPE DISK TO '%BACKUP_DIR%\CTL_AUTO_%%F';
>>"%CMDFILE%" echo SHOW ALL;
exit /b 0

REM ==========================================================================
REM  Helpers
REM ==========================================================================
:log
>>"%LOG%" echo %date% %time% - %~1
exit /b 0

:alert
REM %1 = ERROR, WARNING or INFORMATION   %2 = message (no quotes or apostrophes)
call :log "ALERT %~1: %~2"
set "ALERT_MSG=%~2"
eventcreate /T %~1 /ID 901 /L APPLICATION /SO OracleBackupAuto /D "%ALERT_MSG% [server %COMPUTERNAME%, SID %ORACLE_SID%]" >nul 2>&1
if defined SMTP_SERVER powershell -NoProfile -Command "try { Send-MailMessage -SmtpServer '%SMTP_SERVER%' -From '%MAIL_FROM%' -To '%MAIL_TO%' -Subject '[Oracle Backup %~1] %COMPUTERNAME% %MODE%' -Body '%ALERT_MSG%' } catch { exit 0 }"
exit /b 0

:is_live_lock
REM %1 = lock file. Returns 0 if a live lock exists, 1 if none. Stale locks are removed.
if not exist "%~1" exit /b 1
powershell -NoProfile -Command "if ((Get-Item -LiteralPath '%~1').LastWriteTime -lt (Get-Date).AddHours(-%STALE_LOCK_HOURS%)) { exit 1 } else { exit 0 }"
if errorlevel 1 (
  call :log "Stale lock removed: %~1"
  del "%~1" 2>nul
  exit /b 1
)
exit /b 0

:check_free
REM %1 = minimum free GB on the backup drive (local drives only)
set "COL=%BACKUP_DIR:~1,1%"
if not "%COL%"==":" (
  call :log "BACKUP_DIR is a network path - free space check skipped"
  exit /b 0
)
set "DRV=%BACKUP_DIR:~0,1%"
set "FREE_GB="
for /f %%g in ('powershell -NoProfile -Command "[math]::Floor((Get-PSDrive %DRV%).Free/1GB)"') do set "FREE_GB=%%g"
if not defined FREE_GB (
  call :log "Could not read free space of drive %DRV%"
  exit /b 0
)
call :log "Free space on %DRV%: %FREE_GB% GB, required %~1 GB"
if %FREE_GB% LSS %~1 (
  call :alert ERROR "%MODE% not started - only %FREE_GB% GB free on drive %DRV%"
  set "RC=1"
)
exit /b 0

:db_check
REM database must be OPEN READ WRITE and in ARCHIVELOG mode
set "SQLF=%LOG_DIR%\q_%MODE%_%TS%.sql"
> "%SQLF%" echo set heading off feedback off pagesize 0 verify off
>>"%SQLF%" echo select count(*) from v$database where open_mode='READ WRITE' and log_mode='ARCHIVELOG';
>>"%SQLF%" echo exit
set "VAL="
for /f "tokens=*" %%p in ('sqlplus -s / as sysdba @"%SQLF%"') do if not defined VAL set "VAL=%%p"
del "%SQLF%" 2>nul
call :log "Database state check returned: %VAL%"
if not "%VAL%"=="1" (
  call :alert ERROR "%MODE% not started - database not OPEN READ WRITE in ARCHIVELOG mode or not reachable"
  set "RC=1"
)
exit /b 0

:fra_check
set "SQLF=%LOG_DIR%\q_%MODE%_%TS%.sql"
> "%SQLF%" echo set heading off feedback off pagesize 0 verify off
>>"%SQLF%" echo select nvl(round(space_used/nullif(space_limit,0)*100),-1) from v$recovery_file_dest;
>>"%SQLF%" echo exit
set "VAL="
for /f "tokens=*" %%p in ('sqlplus -s / as sysdba @"%SQLF%"') do if not defined VAL set "VAL=%%p"
del "%SQLF%" 2>nul
if not defined VAL exit /b 0
echo %VAL%| findstr /r /c:"^-*[0-9][0-9]*$" >nul
if errorlevel 1 exit /b 0
call :log "Recovery area usage: %VAL% percent"
if %VAL% GEQ %FRA_ALERT_PCT% call :alert WARNING "Recovery area is %VAL% percent full - archive logs may not be freed"
exit /b 0

:corruption_check
set "SQLF=%LOG_DIR%\q_%MODE%_%TS%.sql"
> "%SQLF%" echo set heading off feedback off pagesize 0 verify off
>>"%SQLF%" echo select count(*) from v$database_block_corruption;
>>"%SQLF%" echo exit
set "VAL="
for /f "tokens=*" %%p in ('sqlplus -s / as sysdba @"%SQLF%"') do if not defined VAL set "VAL=%%p"
del "%SQLF%" 2>nul
call :log "Corrupt blocks recorded: %VAL%"
echo %VAL%| findstr /r /c:"^[0-9][0-9]*$" >nul
if errorlevel 1 (
  call :alert ERROR "VALIDATE could not read the corruption view"
  set "RC=1"
  exit /b 0
)
if not "%VAL%"=="0" (
  call :alert ERROR "VALIDATE found %VAL% corrupt blocks"
  set "RC=1"
)
exit /b 0

:chk_file
REM %1 = status file  %2 = max age in hours  %3 = label
powershell -NoProfile -Command "if (-not (Test-Path '%~1')) { exit 2 }; if ((Get-Item '%~1').LastWriteTime -lt (Get-Date).AddHours(-%~2)) { exit 1 } else { exit 0 }"
if errorlevel 2 (
  call :alert ERROR "%~3 - no successful run recorded yet"
  set "RC=1"
  exit /b 0
)
if errorlevel 1 (
  call :alert ERROR "%~3 - last successful run is older than %~2 hours"
  set "RC=1"
)
exit /b 0

:chk_data
REM newest of FULL.ok and INCR.ok must be younger than MAX_AGE_DATA_H
powershell -NoProfile -Command "$t = @('%STATUS_DIR%\FULL.ok','%STATUS_DIR%\INCR.ok') | Where-Object { Test-Path $_ } | ForEach-Object { (Get-Item $_).LastWriteTime } | Sort-Object -Descending | Select-Object -First 1; if (-not $t) { exit 2 }; if ($t -lt (Get-Date).AddHours(-%MAX_AGE_DATA_H%)) { exit 1 } else { exit 0 }"
if errorlevel 2 (
  call :alert ERROR "Database backup - no successful full or incremental recorded yet"
  set "RC=1"
  exit /b 0
)
if errorlevel 1 (
  call :alert ERROR "Database backup - last successful full or incremental is older than %MAX_AGE_DATA_H% hours"
  set "RC=1"
)
exit /b 0
