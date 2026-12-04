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
REM
REM Optional environment variables:
REM   DB_FILE=name.sql     Import only the file with this name (searched in the folder tree), or
REM                        the file at this path relative to the folder (e.g. public\api\banco.sql);
REM                        without it the folder must contain exactly one .sql file
REM   WAMP_AUTOSTART=0      Never start WAMP; fail when MySQL is not running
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
REM With DB_FILE holding a path (e.g. public\api\banco.sql) the file is taken
REM relative to the folder instead of searched
REM ========================================
if "%MODE%"=="import" if defined DB_FILE set "DB_FILE=%DB_FILE:/=\%"
if "%MODE%"=="import" if defined DB_FILE if not "%DB_FILE%"=="%DB_FILE:\=%" (
    if exist "%TARGET_DIR%\%DB_FILE%" (
        set "SQL_FILE=%TARGET_DIR%\%DB_FILE%"
        set "SQL_COUNT=1"
    )
    goto :after_sql_search
)
echo Searching for .sql files in "%TARGET_DIR%"...
for /r "%TARGET_DIR%" %%F in (*.sql) do call :add_sql "%%~fF"
:after_sql_search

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
REM Make sure the MySQL server is running
REM start_wamp.bat starts WAMP when it is not; with WAMP_AUTOSTART=0 it only checks
REM ========================================
if not exist "%~dp0start_wamp.bat" (
    echo ERROR: start_wamp.bat not found next to this script.
    goto :fail
)

set "START_WAMP_NO_PAUSE=1"
set "START_WAMP_MODE="
if "%WAMP_AUTOSTART%"=="0" set "START_WAMP_MODE=check"
call "%~dp0start_wamp.bat" %START_WAMP_MODE%
if errorlevel 1 goto :fail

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
if "%MODE%"=="import" if defined DB_FILE (
    echo ERROR: No file named "%DB_FILE%" found in "%TARGET_DIR%".
    goto :fail
)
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
REM With DB_FILE set (import mode only) only the file with that name counts
if "%MODE%"=="import" if defined DB_FILE if /I not "%CANDIDATE_NAME%"=="%DB_FILE%" exit /b 0
set /a SQL_COUNT+=1
set "SQL_FILE=%~f1"
echo - Found: %~f1
exit /b 0
