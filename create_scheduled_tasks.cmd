@echo off
REM ==========================================================================
REM  create_scheduled_tasks.cmd  -  creates (or with REMOVE deletes) the tasks
REM  Run from an elevated (Administrator) command prompt.
REM    create_scheduled_tasks.cmd          create / update all tasks
REM    create_scheduled_tasks.cmd REMOVE   delete all tasks
REM ==========================================================================
setlocal EnableExtensions
if not exist "%~dp0backup_config.cmd" (
  echo backup_config.cmd not found. Copy backup_config.example.cmd to backup_config.cmd and edit it.
  exit /b 1
)
call "%~dp0backup_config.cmd"
set "SCRIPT=%~dp0rman_backup.cmd"

if /i "%~1"=="REMOVE" goto :remove

if /i "%TASK_USER%"=="SYSTEM" (
  set "WHO=/RU SYSTEM /RL HIGHEST /F"
) else (
  set "WHO=/RU %TASK_USER% /RP * /RL HIGHEST /F"
)

REM Times are server local time.
schtasks /Create /TN "OraBackup\FULL"     /TR "\"%SCRIPT%\" FULL"     /SC WEEKLY /D SUN /ST 03:00 %WHO%
schtasks /Create /TN "OraBackup\INCR"     /TR "\"%SCRIPT%\" INCR"     /SC WEEKLY /D MON,TUE,WED,THU,FRI,SAT /ST 02:00 %WHO%
schtasks /Create /TN "OraBackup\ARCH"     /TR "\"%SCRIPT%\" ARCH"     /SC MINUTE /MO 30 /ST 00:10 %WHO%
schtasks /Create /TN "OraBackup\COPY"     /TR "\"%SCRIPT%\" COPY"     /SC MINUTE /MO 30 /ST 00:25 %WHO%
schtasks /Create /TN "OraBackup\MAINT"    /TR "\"%SCRIPT%\" MAINT"    /SC DAILY /ST 05:30 %WHO%
schtasks /Create /TN "OraBackup\VALIDATE" /TR "\"%SCRIPT%\" VALIDATE" /SC WEEKLY /D SUN /ST 07:00 %WHO%
schtasks /Create /TN "OraBackup\CHECK"    /TR "\"%SCRIPT%\" CHECK"    /SC HOURLY /MO 1 /ST 00:50 %WHO%

echo.
echo Tasks created. Current state:
schtasks /Query /FO TABLE | findstr /i "OraBackup TaskName"
exit /b 0

:remove
for %%t in (FULL INCR ARCH COPY MAINT VALIDATE CHECK) do schtasks /Delete /TN "OraBackup\%%t" /F
exit /b 0
