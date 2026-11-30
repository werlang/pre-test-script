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
echo [3/3] Starting VS Code...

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
