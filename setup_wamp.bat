@echo off
setlocal

REM Always run from this script folder (important when launched by double-click)
cd /d "%~dp0"

REM ========================================
REM Setup Script for WAMP Development
REM Runs cleanup_wamp.bat, imports the exam database, copies the exam project and opens VS Code
REM ========================================

if not defined WAMP_WWW set "WAMP_WWW=C:\wamp64\www"

echo Starting setup process...
echo.

REM ========================================
REM Step 1: Clean the computer
REM ========================================
echo [1/3] Running cleanup...
echo.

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
REM Step 2: Copy project from flash drive
REM ========================================
echo [2/3] Copying project from flash drive...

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

REM Remove macOS metadata before copying so it never reaches WAMP
echo Removing macOS metadata from source folder...
call :clean_macos_junk "%SOURCE_PATH%"

REM Import the exam database (the .sql inside the exam folder) right before copying
REM Optional module: without import_database.bat the setup just skips the import
echo Importing exam database...
if not exist "%~dp0import_database.bat" (
    echo WARNING: import_database.bat not found next to this script. Skipping database import.
    echo.
    goto :after_import
)

set "IMPORT_DATABASE_NO_PAUSE=1"
call "%~dp0import_database.bat" "%~dp0%SOURCE_FOLDER%"
set "IMPORT_EXIT_CODE=%ERRORLEVEL%"
set "IMPORT_DATABASE_NO_PAUSE="

REM Exit code 3 means the exam has no .sql file, so there is nothing to import
if "%IMPORT_EXIT_CODE%"=="3" (
    echo Skipping database import.
) else if not "%IMPORT_EXIT_CODE%"=="0" (
    echo ERROR: Database import failed. Setup aborted.
    pause
    exit /b 1
)
echo.

:after_import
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

REM ========================================
REM Step 3: Start VS Code
REM ========================================
echo [3/3] Starting monitor and VS Code...

REM Monitor records Ollama / LM Studio / llama.cpp activity during the test (finish_test.bat stops it)
if /I "%SETUP_WAMP_SKIP_MONITOR%"=="1" goto :after_monitor
if not exist "%~dp0Monitor.ps1" (
    echo WARNING: Monitor.ps1 not found next to this script. Skipping monitor.
    goto :after_monitor
)
:start_monitor
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Monitor.ps1" -SetupDrive "%~d0"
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

if /I "%SETUP_WAMP_SKIP_CODE_LAUNCH%"=="1" (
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
