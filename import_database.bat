@echo off
setlocal

REM ========================================
REM Import an exam .sql file into the WAMP MySQL
REM
REM Usage:
REM   import_database.bat <folder>           Finds the .sql inside <folder> (recursive) and runs it
REM   import_database.bat <folder> cleanup   Only drops the database(s) named in that .sql
REM
REM Exit codes: 0 = success, 1 = error, 3 = no .sql file found in <folder>
REM ========================================

REM Always run from this script folder (important when launched by double-click)
REM so a relative <folder> is resolved next to this script
cd /d "%~dp0"

if not defined MYSQL_USER set "MYSQL_USER=root"
REM If the MySQL root user has a password, set MYSQL_PASS before running this script

set "TARGET_DIR=%~1"
set "SQL_FILE="
set "SQL_COUNT=0"

if "%TARGET_DIR%"=="" (
    echo ERROR: Missing folder argument.
    echo Usage: import_database.bat ^<folder^> [cleanup]
    goto :fail
)

set "MODE=import"
if /I "%~2"=="cleanup" set "MODE=cleanup"
if /I "%~2"=="/cleanup" set "MODE=cleanup"
if /I "%~2"=="--cleanup" set "MODE=cleanup"
if not "%~2"=="" if "%MODE%"=="import" (
    echo ERROR: Unknown argument "%~2". Use no second argument to import, or "cleanup" to drop the database.
    goto :fail
)

if not exist "%TARGET_DIR%\" (
    echo ERROR: Folder not found: "%TARGET_DIR%"
    goto :fail
)

for %%I in ("%TARGET_DIR%") do set "TARGET_DIR=%%~fI"

REM ========================================
REM Find the .sql file inside the folder (recursive)
REM macOS AppleDouble files (._*.sql) are ignored
REM ========================================
echo Searching for .sql files in "%TARGET_DIR%"...
for /r "%TARGET_DIR%" %%F in (*.sql) do call :add_sql "%%~fF"

if "%SQL_COUNT%"=="0" goto :no_sql

if not "%SQL_COUNT%"=="1" (
    echo ERROR: Found %SQL_COUNT% .sql files. Keep only one .sql file in the folder.
    goto :fail
)

REM ========================================
REM Find the WAMP MySQL client (MySQL first, MariaDB as fallback)
REM ========================================
if not defined MYSQL_BIN for /d %%D in ("C:\wamp64\bin\mysql\*") do set "MYSQL_BIN=%%~fD\bin\mysql.exe"
if not defined MYSQL_BIN for /d %%D in ("C:\wamp\bin\mysql\*") do set "MYSQL_BIN=%%~fD\bin\mysql.exe"
if not defined MYSQL_BIN for /d %%D in ("C:\wamp64\bin\mariadb\*") do set "MYSQL_BIN=%%~fD\bin\mysql.exe"
if not defined MYSQL_BIN for /d %%D in ("C:\wamp\bin\mariadb\*") do set "MYSQL_BIN=%%~fD\bin\mysql.exe"

if not defined MYSQL_BIN (
    echo ERROR: WAMP MySQL/MariaDB not found under C:\wamp64\bin or C:\wamp\bin.
    goto :fail
)

if not exist "%MYSQL_BIN%" (
    echo ERROR: mysql.exe not found at "%MYSQL_BIN%".
    goto :fail
)

echo Using: "%MYSQL_BIN%"
echo SQL file: "%SQL_FILE%"
echo.

REM ========================================
REM Make sure the MySQL server is running; if not, start WAMP and wait for it
REM ========================================
for %%I in ("%MYSQL_BIN%") do set "MYSQLADMIN_BIN=%%~dpImysqladmin.exe"
if not defined MYSQL_START_TIMEOUT set "MYSQL_START_TIMEOUT=60"

call :mysql_ping
if not errorlevel 1 goto :mysql_ready

echo MySQL server is not running. Starting WAMP...
call :start_wamp
if errorlevel 1 goto :fail

echo Waiting for MySQL to start (up to %MYSQL_START_TIMEOUT% seconds)...
set "WAIT_SECONDS=0"

:wait_mysql
call :mysql_ping
if not errorlevel 1 goto :mysql_ready
if %WAIT_SECONDS% GEQ %MYSQL_START_TIMEOUT% (
    echo ERROR: MySQL did not start after %MYSQL_START_TIMEOUT% seconds. Check the WAMP icon ^(it must be green^).
    goto :fail
)
REM ping is used as a 2-second sleep (timeout fails when input is redirected)
ping -n 3 127.0.0.1 >nul
set /a WAIT_SECONDS+=2
goto :wait_mysql

:mysql_ready
echo MySQL server is running.
echo.

if "%MODE%"=="cleanup" goto :cleanup

REM ========================================
REM Import: run the .sql file as-is
REM ========================================
echo Importing database...

if defined MYSQL_PASS (
    "%MYSQL_BIN%" -u %MYSQL_USER% -p%MYSQL_PASS% --default-character-set=utf8mb4 < "%SQL_FILE%"
) else (
    "%MYSQL_BIN%" -u %MYSQL_USER% --default-character-set=utf8mb4 < "%SQL_FILE%"
)

if errorlevel 1 (
    echo ERROR: Import failed. Check that WAMP is running with MySQL started ^(green icon^).
    goto :fail
)

echo Database imported successfully.
goto :done

REM ========================================
REM Cleanup: drop every database the script creates or uses
REM Names come from CREATE DATABASE/SCHEMA and USE statements in the .sql file
REM MySQL system databases are never dropped
REM ========================================
:cleanup
echo Dropping database(s) from the .sql file...

powershell -NoProfile -ExecutionPolicy Bypass -Command "& { $sql = Get-Content -LiteralPath $env:SQL_FILE -Raw -Encoding UTF8; $pattern = '(?im)^\s*(?:CREATE\s+(?:DATABASE|SCHEMA)\s+(?:IF\s+NOT\s+EXISTS\s+)?|USE\s+)\x60?([A-Za-z0-9_$]+)\x60?'; $names = @([regex]::Matches($sql, $pattern) | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique | Where-Object { @('mysql', 'information_schema', 'performance_schema', 'sys') -notcontains $_.ToLower() }); if ($names.Count -eq 0) { Write-Host 'ERROR: No exam database (CREATE DATABASE or USE) found in the SQL file.'; exit 2 }; $mysqlArgs = @('-u', $env:MYSQL_USER); if ($env:MYSQL_PASS) { $mysqlArgs += ('-p' + $env:MYSQL_PASS) }; foreach ($name in $names) { Write-Host ('- Dropping database: ' + $name); & $env:MYSQL_BIN @mysqlArgs -e ('DROP DATABASE IF EXISTS ' + [char]96 + $name + [char]96 + ';'); if ($LASTEXITCODE -ne 0) { exit 1 } }; exit 0 }"

set "CLEANUP_EXIT_CODE=%ERRORLEVEL%"

REM Exit code 2 means no database name was found (message already shown)
if "%CLEANUP_EXIT_CODE%"=="2" goto :fail

if not "%CLEANUP_EXIT_CODE%"=="0" (
    echo ERROR: Cleanup failed. Check that WAMP is running with MySQL started ^(green icon^).
    goto :fail
)

echo Database cleanup finished.
goto :done

:done
echo.
if /I not "%IMPORT_DATABASE_NO_PAUSE%"=="1" pause
exit /b 0

:fail
echo.
if /I not "%IMPORT_DATABASE_NO_PAUSE%"=="1" pause
exit /b 1

:no_sql
echo No .sql file found in "%TARGET_DIR%". Nothing to do.
echo.
if /I not "%IMPORT_DATABASE_NO_PAUSE%"=="1" pause
exit /b 3

REM ========================================
REM Register one .sql file found by the recursive search
REM Usage: call :add_sql "C:\path\to\file.sql"
REM ========================================
:add_sql
REM *.sql also matches 8.3 short names (e.g. data.sqlite), so check the real extension
if /I not "%~x1"==".sql" exit /b 0
set "CANDIDATE_NAME=%~nx1"
if "%CANDIDATE_NAME:~0,2%"=="._" exit /b 0
set /a SQL_COUNT+=1
set "SQL_FILE=%~f1"
echo - Found: %~f1
exit /b 0

REM ========================================
REM Check whether the MySQL server answers
REM mysqladmin ping returns 0 whenever the server is up (even on access denied),
REM so a wrong password is not mistaken for a stopped server
REM ========================================
:mysql_ping
if exist "%MYSQLADMIN_BIN%" (
    "%MYSQLADMIN_BIN%" -u %MYSQL_USER% ping >nul 2>&1
) else if defined MYSQL_PASS (
    "%MYSQL_BIN%" -u %MYSQL_USER% -p%MYSQL_PASS% -e "SELECT 1" >nul 2>&1
) else (
    "%MYSQL_BIN%" -u %MYSQL_USER% -e "SELECT 1" >nul 2>&1
)
exit /b %ERRORLEVEL%

REM ========================================
REM Start WAMP as the lab administrator, like the lab shortcut does:
REM   runas.exe /user:Administrador /savecred "cmd /C c:\wamp64\wampmanager.exe"
REM Running wampmanager.exe directly asks for the admin password and breaks.
REM /savecred reuses the password saved by the shortcut (asked only the first time).
REM If WAMP is already open (services stopped), the MySQL/MariaDB services are
REM started the same way. runas returns right away; the caller waits for MySQL.
REM ========================================
:start_wamp
if not defined WAMP_ADMIN_USER set "WAMP_ADMIN_USER=Administrador"
if not defined WAMP_MANAGER if exist "C:\wamp64\wampmanager.exe" set "WAMP_MANAGER=C:\wamp64\wampmanager.exe"
if not defined WAMP_MANAGER if exist "C:\wamp\wampmanager.exe" set "WAMP_MANAGER=C:\wamp\wampmanager.exe"

tasklist /FI "IMAGENAME eq wampmanager.exe" 2>nul | find /I "wampmanager.exe" >nul
if not errorlevel 1 (
    echo - WAMP is already open. Starting the MySQL/MariaDB service as %WAMP_ADMIN_USER%...
    "%SystemRoot%\System32\runas.exe" /user:%WAMP_ADMIN_USER% /savecred "cmd /C net start wampmysqld64 & net start wampmysqld & net start wampmariadb64 & net start wampmariadb"
    exit /b 0
)

if not defined WAMP_MANAGER (
    echo ERROR: wampmanager.exe not found in C:\wamp64 or C:\wamp. Start WAMP manually.
    exit /b 1
)

echo - Launching "%WAMP_MANAGER%" as %WAMP_ADMIN_USER%...
"%SystemRoot%\System32\runas.exe" /user:%WAMP_ADMIN_USER% /savecred "cmd /C %WAMP_MANAGER%"
if errorlevel 1 (
    echo ERROR: Could not start WAMP as %WAMP_ADMIN_USER%. Open WAMP with the lab shortcut and try again.
    exit /b 1
)
exit /b 0
