@echo off
setlocal

REM ========================================
REM Start WAMP and wait until the MySQL server answers
REM
REM Usage:
REM   start_wamp.bat          Starts WAMP (as the lab administrator) when MySQL is not running
REM   start_wamp.bat check    Only checks that MySQL is running, never starts WAMP
REM
REM Exit codes: 0 = MySQL is running, 1 = error
REM ========================================

REM Always run from this script folder (important when launched by double-click)
cd /d "%~dp0"

if not defined MYSQL_USER set "MYSQL_USER=root"
REM If the MySQL root user has a password, set MYSQL_PASS before running this script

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

REM ========================================
REM Make sure the MySQL server is running; if not, start WAMP and wait for it
REM ========================================
for %%I in ("%MYSQL_BIN%") do set "MYSQLADMIN_BIN=%%~dpImysqladmin.exe"
if not defined MYSQL_START_TIMEOUT set "MYSQL_START_TIMEOUT=60"

call :mysql_ping
if not errorlevel 1 goto :mysql_ready

if /I "%~1"=="check" (
    echo ERROR: MySQL server is not running and starting WAMP is disabled ^(startWamp=false^).
    goto :fail
)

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
if /I not "%START_WAMP_NO_PAUSE%"=="1" pause
exit /b 0

:fail
echo.
if /I not "%START_WAMP_NO_PAUSE%"=="1" pause
exit /b 1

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
