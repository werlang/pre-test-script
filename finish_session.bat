@echo off
setlocal

REM Always run from this script folder (important when launched by double-click)
cd /d "%~dp0"

REM ========================================
REM Finish Session Script
REM Runs the operations enabled in the optional settings.json (see README.md):
REM copy the project back to the pendrive, stop the monitor and run cleanup.
REM A setting that is not present keeps its default (enabled).
REM ========================================

REM ========================================
REM Load the optional settings.json: every setting present becomes a variable
REM Done before delayed expansion is enabled, so a "!" in a value is kept
REM ========================================
set "SETTINGS_ERROR="
if exist "%~dp0settings.json" (
    if not exist "%~dp0Read-Settings.ps1" (
        echo ERROR: settings.json found but Read-Settings.ps1 is missing next to this script.
        pause
        exit /b 1
    )
    for /f "usebackq tokens=1* delims==" %%A in (`powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Read-Settings.ps1" -Path "%~dp0settings.json"`) do set "%%A=%%B"
)
if defined SETTINGS_ERROR (
    echo ERROR: Invalid settings.json. Fix it and run again.
    pause
    exit /b 1
)

setlocal enabledelayedexpansion

if not defined WAMP_WWW set "WAMP_WWW=C:\wamp64\www"
REM Pendrive = drive where this script lives
set "DISK=%~d0"

REM ========================================
REM Steps 1-3: Copy the project back to the pendrive (setting: copyProjectBack)
REM ========================================
if "%CFG_COPY_BACK%"=="0" (
    echo Copying the project back is disabled in settings.json. Skipping.
    if not "%CFG_CLEANUP%"=="0" echo WARNING: Cleanup will delete the project from %WAMP_WWW% without a copy.
    goto :after_copy
)

REM Step 1: Pick the project (settings.json sourceFolder or SOURCE_FOLDER, otherwise scan www)
if defined SOURCE_FOLDER (
    if not exist "%WAMP_WWW%\%SOURCE_FOLDER%\" (
        echo ERROR: Project folder not found: %WAMP_WWW%\%SOURCE_FOLDER%
        pause
        exit /b 1
    )
    set "PROJECT=%SOURCE_FOLDER%"
    echo Using project: !PROJECT!
    goto :ask_destination
)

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

:ask_destination
REM Step 2: Destination folder on the pendrive (settings.json destinationFolder, otherwise ask)
echo.
if defined CFG_DESTINATION_FOLDER (
    set "DEST_NAME=%CFG_DESTINATION_FOLDER%"
    echo Destination folder on %DISK%: !DEST_NAME!
) else (
    set /p "DEST_NAME=Destination folder on %DISK% (it is created if missing): "
)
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

:after_copy

REM ========================================
REM Step 4: Stop the monitor (settings: monitorLocalLlm, monitorExternalDrive)
REM Its log is saved inside the copied project folder, or next to this script
REM when the project is not copied back
REM ========================================
set "MONITOR_ON="
if not "%CFG_MONITOR_LLM%"=="0" set "MONITOR_ON=1"
if not "%CFG_MONITOR_DRIVE%"=="0" set "MONITOR_ON=1"
if not defined MONITOR_ON goto :after_monitor
if not exist "%~dp0Monitor.ps1" goto :after_monitor

set "LOG_DIR=%~dp0"
if not "%CFG_COPY_BACK%"=="0" set "LOG_DIR=%DEST%"
pushd "%LOG_DIR%"
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Monitor.ps1" -Shutdown
set "MONITOR_EXIT=!ERRORLEVEL!"
popd
if not "!MONITOR_EXIT!"=="0" (
    echo.
    echo WARNING: Monitor log was NOT exported ^(code !MONITOR_EXIT!^).
    choice /C YN /M "Run cleanup anyway"
    if errorlevel 2 exit /b 1
)

:after_monitor

REM ========================================
REM Step 5: Run cleanup (setting: cleanup)
REM ========================================
echo.
if "%CFG_CLEANUP%"=="0" (
    echo Cleanup is disabled in settings.json. Skipping cleanup.
    goto :finished
)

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
    echo ERROR: Cleanup failed.
    if defined DEST echo Files were copied to !DEST!
    pause
    exit /b 1
)

:finished
echo.
echo Session finished.
if defined DEST echo Files saved at !DEST!
pause
