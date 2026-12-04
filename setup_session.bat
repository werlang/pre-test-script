@echo off
setlocal

REM Always run from this script folder (important when launched by double-click)
cd /d "%~dp0"

REM ========================================
REM Session Setup Script
REM Runs the operations enabled in the optional settings.json (see README.md):
REM cleanup, WAMP start, macOS metadata removal, database import, project copy,
REM monitoring and VS Code launch. A setting that is not present keeps its default (enabled).
REM ========================================

REM ========================================
REM Load the optional settings.json: every setting present becomes a variable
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

if not defined WAMP_WWW set "WAMP_WWW=C:\wamp64\www"

echo Starting setup process...
echo.

REM ========================================
REM Step 1: Clean the computer (setting: cleanup)
REM ========================================
echo [1/4] Running cleanup...
echo.

if "%CFG_CLEANUP%"=="0" (
    echo Cleanup is disabled in settings.json. Skipping cleanup.
    echo.
    goto :after_cleanup
)

REM Optional module: without cleanup_wamp.bat the setup just skips this step
if not exist "%~dp0cleanup_wamp.bat" (
    echo WARNING: cleanup_wamp.bat not found next to this script. Skipping cleanup.
    echo.
    goto :after_cleanup
)

REM Cleanup must not pause on success; setup pauses once at the end
set "CLEANUP_WAMP_NO_PAUSE=1"
call "%~dp0cleanup_wamp.bat"
set "CLEANUP_EXIT_CODE=%ERRORLEVEL%"
set "CLEANUP_WAMP_NO_PAUSE="
if not "%CLEANUP_EXIT_CODE%"=="0" (
    echo ERROR: Cleanup failed. Setup aborted.
    pause
    exit /b 1
)

:after_cleanup

REM ========================================
REM Step 2: Start WAMP (setting: startWamp, passed on as WAMP_AUTOSTART)
REM ========================================
echo [2/4] Starting WAMP...

if "%WAMP_AUTOSTART%"=="0" (
    echo WAMP start is disabled in settings.json. Skipping.
    echo.
    goto :after_wamp
)

REM Optional module: without start_wamp.bat the setup just skips this step
if not exist "%~dp0start_wamp.bat" (
    echo WARNING: start_wamp.bat not found next to this script. Skipping WAMP start.
    echo.
    goto :after_wamp
)

set "START_WAMP_NO_PAUSE=1"
call "%~dp0start_wamp.bat"
set "START_WAMP_EXIT_CODE=%ERRORLEVEL%"
set "START_WAMP_NO_PAUSE="
if not "%START_WAMP_EXIT_CODE%"=="0" (
    echo ERROR: Could not start WAMP. Setup aborted.
    pause
    exit /b 1
)

:after_wamp

REM ========================================
REM Step 3: Prepare the project from the flash drive
REM (settings: sourceFolder, removeMacosJunk, importDb, dbFile, copyProject)
REM ========================================
echo [3/4] Preparing the project from the flash drive...

REM The source folder is only needed when one of its three operations is enabled
set "NEED_SOURCE="
if not "%CFG_REMOVE_MACOS_JUNK%"=="0" set "NEED_SOURCE=1"
if not "%CFG_IMPORT_DB%"=="0" set "NEED_SOURCE=1"
if not "%CFG_COPY_PROJECT%"=="0" set "NEED_SOURCE=1"
if not defined NEED_SOURCE (
    echo macOS metadata removal, database import and project copy are disabled in settings.json. Skipping.
    echo.
    goto :after_project
)

REM Source folder: settings.json (sourceFolder), then the SOURCE_FOLDER variable, then ask
if defined SOURCE_FOLDER (
    echo Using source folder name: %SOURCE_FOLDER%
) else (
    set /p "SOURCE_FOLDER=Enter source folder name on flash drive: "
)

if "%SOURCE_FOLDER%"=="" (
    echo ERROR: Source folder name cannot be empty.
    pause
    exit /b 1
)

if not "%SOURCE_FOLDER%"=="%SOURCE_FOLDER:\=%" (
    echo ERROR: Source folder name cannot contain path separators.
    pause
    exit /b 1
)

if not "%SOURCE_FOLDER%"=="%SOURCE_FOLDER:/=%" (
    echo ERROR: Source folder name cannot contain path separators.
    pause
    exit /b 1
)

if "%SOURCE_FOLDER%"==".." (
    echo ERROR: Source folder name cannot be ..
    pause
    exit /b 1
)

if not "%SOURCE_FOLDER%"=="%SOURCE_FOLDER:..=%" (
    echo ERROR: Source folder name cannot contain ..
    pause
    exit /b 1
)

set "SOURCE_PATH=.\%SOURCE_FOLDER%"
set "PROJECT_DEST=%WAMP_WWW%\%SOURCE_FOLDER%"

if not exist "%SOURCE_PATH%" (
    echo ERROR: Source folder not found at %SOURCE_PATH%
    pause
    exit /b 1
)

REM Remove macOS metadata before copying so it never reaches WAMP (setting: removeMacosJunk)
if "%CFG_REMOVE_MACOS_JUNK%"=="0" (
    echo macOS metadata removal is disabled in settings.json. Skipping.
    goto :after_macos_cleanup
)
echo Removing macOS metadata from source folder...
call :clean_macos_junk "%SOURCE_PATH%"
:after_macos_cleanup

REM Import the database (the .sql inside the source folder, or dbFile) right before copying
REM (setting: importDb)
if "%CFG_IMPORT_DB%"=="0" (
    echo Database import is disabled in settings.json. Skipping.
    echo.
    goto :after_import
)

REM Optional module: without import_database.bat the setup just skips the import
echo Importing database...
if not exist "%~dp0import_database.bat" (
    echo WARNING: import_database.bat not found next to this script. Skipping database import.
    echo.
    goto :after_import
)

set "IMPORT_DATABASE_NO_PAUSE=1"
call "%~dp0import_database.bat" "%~dp0%SOURCE_FOLDER%"
set "IMPORT_EXIT_CODE=%ERRORLEVEL%"
set "IMPORT_DATABASE_NO_PAUSE="

REM Exit code 3 means the source folder has no .sql file, so there is nothing to import
if "%IMPORT_EXIT_CODE%"=="3" (
    echo Skipping database import.
) else if not "%IMPORT_EXIT_CODE%"=="0" (
    echo ERROR: Database import failed. Setup aborted.
    pause
    exit /b 1
)
echo.

:after_import

REM Copy the project to the WAMP folder (setting: copyProject)
if "%CFG_COPY_PROJECT%"=="0" (
    echo Project copy is disabled in settings.json. Skipping.
    echo.
    goto :after_project
)

echo Copying from %SOURCE_PATH% to %PROJECT_DEST%...
robocopy "%SOURCE_PATH%" "%PROJECT_DEST%" /E /COPY:DAT /R:2 /W:1 /NFL /NDL /NJH /NJS /NP >nul
set "COPY_EXIT_CODE=%ERRORLEVEL%"

if %COPY_EXIT_CODE% GEQ 8 (
    echo ERROR: Failed to copy files. Robocopy exit code: %COPY_EXIT_CODE%
    pause
    exit /b 1
)

echo Files copied successfully.
echo.

:after_project

REM ========================================
REM Step 4: Start the monitor and VS Code
REM ========================================
echo [4/4] Starting monitor and VS Code...

REM Monitor records LLM process activity and device connections (finish_session.bat stops it)
REM (settings: monitorLocalLlm, llmProcesses, monitorExternalDrive)
set "MONITOR_ON="
if not "%CFG_MONITOR_LLM%"=="0" set "MONITOR_ON=1"
if not "%CFG_MONITOR_DRIVE%"=="0" set "MONITOR_ON=1"
if not defined MONITOR_ON (
    echo Monitoring is disabled in settings.json. Skipping monitor.
    goto :after_monitor
)
if /I "%SETUP_WAMP_SKIP_MONITOR%"=="1" goto :after_monitor
if not exist "%~dp0Monitor.ps1" (
    echo WARNING: Monitor.ps1 not found next to this script. Skipping monitor.
    goto :after_monitor
)

REM Monitor.ps1 options: the setup drive is whitelisted only when devices are monitored
set "MONITOR_ARGS=-SetupDrive %~d0"
if "%CFG_MONITOR_DRIVE%"=="0" set "MONITOR_ARGS=-NoDevices"
if "%CFG_MONITOR_LLM%"=="0" set "MONITOR_ARGS=%MONITOR_ARGS% -NoLlm"
if not "%CFG_MONITOR_LLM%"=="0" if defined CFG_LLM_PROCESSES set "MONITOR_ARGS=%MONITOR_ARGS% -LlmProcesses "%CFG_LLM_PROCESSES%""

:start_monitor
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Monitor.ps1" %MONITOR_ARGS%
set "MONITOR_EXIT=%ERRORLEVEL%"
if "%MONITOR_EXIT%"=="0" goto :after_monitor
echo.
if "%MONITOR_EXIT%"=="2" (
    choice /C KSA /M "Monitor is already running. [K]eep existing, [S]top old and restart, or [A]bort"
    if errorlevel 3 exit /b 1
    if errorlevel 2 goto :restart_monitor
    goto :after_monitor
)
choice /C RSA /M "Monitor did not start (code %MONITOR_EXIT%). [R]etry, [S]kip monitor, or [A]bort"
if errorlevel 3 exit /b 1
if errorlevel 2 goto :after_monitor
goto :start_monitor

:restart_monitor
echo Stopping previous monitor session...
pushd "%TEMP%"
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Monitor.ps1" -Shutdown
popd
goto :start_monitor
:after_monitor

REM Open the copied project in VS Code (setting: openInVscode; needs copyProject)
if "%CFG_OPEN_VSCODE%"=="0" (
    echo VS Code launch is disabled in settings.json. Skipping.
) else if "%CFG_COPY_PROJECT%"=="0" (
    echo Skipping VS Code launch: the project was not copied.
) else if /I "%SETUP_WAMP_SKIP_CODE_LAUNCH%"=="1" (
    echo Skipping VS Code launch.
) else (
    start "" code "%PROJECT_DEST%"
)

echo.
echo ========================================
echo Setup completed successfully!
echo ========================================
echo.
if /I not "%SETUP_WAMP_NO_PAUSE%"=="1" pause
exit /b 0

REM ========================================
REM Remove macOS metadata from a folder tree
REM Usage: call :clean_macos_junk "C:\path\to\folder"
REM ========================================
:clean_macos_junk
setlocal
set "MACOS_TARGET=%~1"

if not exist "%MACOS_TARGET%" (
    echo   WARNING: Folder not found, skipping macOS cleanup: %MACOS_TARGET%
    goto :clean_macos_junk_end
)

REM AppleDouble files (resource forks) and Finder metadata
del /F /Q /S /A "%MACOS_TARGET%\._*" 2>nul
del /F /Q /S /A "%MACOS_TARGET%\.DS_Store" 2>nul
del /F /Q /S /A "%MACOS_TARGET%\.localized" 2>nul
del /F /Q /S /A "%MACOS_TARGET%\.apdisk" 2>nul
del /F /Q /S /A "%MACOS_TARGET%\.VolumeIcon.icns" 2>nul
del /F /Q /S /A "%MACOS_TARGET%\.com.apple.timemachine.donotpresent" 2>nul

REM macOS metadata folders (Spotlight index, trash, fsevents, temporary items)
for /d /r "%MACOS_TARGET%" %%D in (.Spotlight-V100 .Trashes .fseventsd .TemporaryItems .AppleDouble .DocumentRevisions-V100) do (
    rd /S /Q "%%D" 2>nul
)

echo   macOS metadata cleanup finished.

:clean_macos_junk_end
endlocal
exit /b 0
