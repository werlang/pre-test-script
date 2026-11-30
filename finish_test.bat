@echo off
setlocal enabledelayedexpansion

REM Always run from this script folder (important when launched by double-click)
cd /d "%~dp0"

REM ========================================
REM Finish Test Script
REM Copies the student project from WAMP www to the pendrive, then runs cleanup
REM ========================================

if not defined WAMP_WWW set "WAMP_WWW=C:\wamp64\www"
REM Pendrive = drive where this script lives
set "DISK=%~d0"

REM Step 1: Scan www for project folders
set COUNT=0
for /d %%D in ("%WAMP_WWW%\*") do (
    set /a COUNT+=1
    set "PROJECT_!COUNT!=%%~nxD"
)

if %COUNT%==0 (
    echo No project folder found in %WAMP_WWW%. Nothing to copy.
    pause
    exit /b 1
)

if %COUNT%==1 (
    set "CHOICE=1"
    echo Found project: !PROJECT_1!
) else (
    echo Projects found in %WAMP_WWW%:
    for /l %%I in (1,1,%COUNT%) do echo   %%I^) !PROJECT_%%I!
    set /p "CHOICE=Choose the project number to copy: "
)

if not defined PROJECT_%CHOICE% (
    echo Invalid choice.
    pause
    exit /b 1
)
set "PROJECT=!PROJECT_%CHOICE%!"

REM Step 2: Ask the destination folder on the pendrive
echo.
set /p "DEST_NAME=Destination folder on %DISK% (it is created if missing): "
if "%DEST_NAME%"=="" (
    echo No destination given.
    pause
    exit /b 1
)
for /f "delims=:*?<>|" %%A in ("%DEST_NAME%") do if not "%%A"=="%DEST_NAME%" (
    echo ERROR: Destination name has invalid characters.
    pause
    exit /b 1
)
set "DEST=%DISK%\%DEST_NAME%\%PROJECT%"

REM Step 3: Copy (robocopy exit codes below 8 mean success)
echo.
echo Copying "%WAMP_WWW%\%PROJECT%" to "%DEST%"...
robocopy "%WAMP_WWW%\%PROJECT%" "%DEST%" /E /COPY:DAT /R:2 /W:1 /NFL /NDL /NJH /NJS /NP
if %ERRORLEVEL% GEQ 8 (
    echo ERROR: Copy failed. Cleanup NOT executed.
    pause
    exit /b 1
)
echo Copy completed.

REM Step 4: Stop the monitor; its log is saved inside the copied project folder
if exist "%~dp0Monitor.ps1" (
    pushd "%DEST%"
    powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Monitor.ps1" -Shutdown
    set "MONITOR_EXIT=!ERRORLEVEL!"
    popd
    if not "!MONITOR_EXIT!"=="0" (
        echo.
        echo WARNING: Monitor log was NOT exported ^(code !MONITOR_EXIT!^).
        choice /C YN /M "Run cleanup anyway"
        if errorlevel 2 exit /b 1
    )
)

REM Step 5: Run cleanup
echo.
if not exist "%~dp0cleanup_wamp.bat" (
    echo WARNING: cleanup_wamp.bat not found. Skipping cleanup.
    pause
    exit /b 1
)
REM Cleanup must run without delayed expansion (it was written for plain mode)
setlocal disabledelayedexpansion
set "CLEANUP_WAMP_NO_PAUSE=1"
call "%~dp0cleanup_wamp.bat"
set "CLEANUP_EXIT_CODE=%ERRORLEVEL%"
endlocal & set "CLEANUP_EXIT_CODE=%CLEANUP_EXIT_CODE%"
if not "%CLEANUP_EXIT_CODE%"=="0" (
    echo ERROR: Cleanup failed. Files were copied to %DEST%
    pause
    exit /b 1
)

echo.
echo Test finished. Files saved at %DEST%
pause
