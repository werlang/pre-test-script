@echo off
setlocal

if not defined EXTENSION_LIST set "EXTENSION_LIST=%~dp0extensions.txt"

if /I "%~1"=="__SYNC_EXT__" goto :sync_extensions

REM Always run from this script folder (important when launched by double-click)
cd /d "%~dp0"

REM ========================================
REM Cleanup Script for WAMP Lab Computers
REM Can run on its own or be called by setup_session.bat and finish_session.bat
REM ========================================

if not defined USER_PROFILE_ROOT set "USER_PROFILE_ROOT=%USERPROFILE%"
if not defined DOC_PATH set "DOC_PATH=D:\Documentos\aluno"
if not defined DOCS_PATH set "DOCS_PATH=D:\Documents\aluno"
if not defined ALUNO_PROFILE set "ALUNO_PROFILE=C:\Users\aluno"
if not defined WAMP_WWW set "WAMP_WWW=C:\wamp64\www"

echo Starting cleanup process...
echo.

REM ========================================
REM Step 1: Clean Current User Folders
REM ========================================
echo [1/7] Cleaning current user folders...

REM Clean all common user folder variations (handles both EN and PT-BR)
echo - Cleaning Downloads...
if exist "%USER_PROFILE_ROOT%\Downloads" rd /s /q "%USER_PROFILE_ROOT%\Downloads" 2>nul & md "%USER_PROFILE_ROOT%\Downloads" 2>nul

echo - Cleaning Documents/Documentos...
if exist "%USER_PROFILE_ROOT%\Documents" rd /s /q "%USER_PROFILE_ROOT%\Documents" 2>nul & md "%USER_PROFILE_ROOT%\Documents" 2>nul
if exist "%USER_PROFILE_ROOT%\Documentos" rd /s /q "%USER_PROFILE_ROOT%\Documentos" 2>nul & md "%USER_PROFILE_ROOT%\Documentos" 2>nul

echo - Cleaning Pictures/Imagens...
if exist "%USER_PROFILE_ROOT%\Pictures" rd /s /q "%USER_PROFILE_ROOT%\Pictures" 2>nul & md "%USER_PROFILE_ROOT%\Pictures" 2>nul
if exist "%USER_PROFILE_ROOT%\Imagens" rd /s /q "%USER_PROFILE_ROOT%\Imagens" 2>nul & md "%USER_PROFILE_ROOT%\Imagens" 2>nul

echo - Cleaning Videos...
if exist "%USER_PROFILE_ROOT%\Videos" rd /s /q "%USER_PROFILE_ROOT%\Videos" 2>nul & md "%USER_PROFILE_ROOT%\Videos" 2>nul

echo - Cleaning Music...
if exist "%USER_PROFILE_ROOT%\Music" rd /s /q "%USER_PROFILE_ROOT%\Music" 2>nul & md "%USER_PROFILE_ROOT%\Music" 2>nul

echo - Cleaning Desktop...
if exist "%USER_PROFILE_ROOT%\Desktop" rd /s /q "%USER_PROFILE_ROOT%\Desktop" 2>nul & md "%USER_PROFILE_ROOT%\Desktop" 2>nul

echo Current user folders cleaned successfully.
echo.

REM ========================================
REM Step 2: Clean ALUNO Public Folders
REM ========================================
echo [2/7] Cleaning ALUNO public folders...

for /d %%D in ("%DOC_PATH%\*") do (
    echo Cleaning folder: %%~nxD
    del /f /q "%%D\*.*" 2>nul
    for /d %%S in ("%%D\*") do (
        rmdir /s /q "%%S" 2>nul
    )
)
for /d %%D in ("%DOCS_PATH%\*") do (
    echo Cleaning folder: %%~nxD
    del /f /q "%%D\*.*" 2>nul
    for /d %%S in ("%%D\*") do (
        rmdir /s /q "%%S" 2>nul
    )
)

REM ========================================
REM Step 3: Clean ALUNO User Profile Folder
REM ========================================
echo [3/7] Cleaning ALUNO user profile folder...

if not exist "%ALUNO_PROFILE%" (
    echo - ALUNO user profile not found, skipping...
    goto :skip_aluno_profile
)

echo - Found ALUNO profile at: %ALUNO_PROFILE%

REM Delete all files in root (excluding dot-starting, hidden, and system files)
echo - Cleaning ALUNO profile root files...
for %%F in ("%ALUNO_PROFILE%\*") do (
    set "fname=%%~nxF"
    set "fattr=%%~aF"
    setlocal enabledelayedexpansion
    if not "!fname:~0,1!"=="." (
        if "!fattr:~3,1!" NEQ "h" if "!fattr:~4,1!" NEQ "s" (
            del /F /Q "%%F" 2>nul
        )
    )
    endlocal
)

REM Delete all folders EXCEPT dot-starting, AppData, and hidden/system folders
echo - Cleaning ALUNO profile folders...
for /d %%D in ("%ALUNO_PROFILE%\*") do (
    set "dname=%%~nxD"
    set "dattr=%%~aD"
    setlocal enabledelayedexpansion
    if not "!dname:~0,1!"=="." (
        if /I not "!dname!"=="AppData" (
            if "!dattr:~3,1!" NEQ "h" if "!dattr:~4,1!" NEQ "s" (
                echo   Removing: %%~nxD
                rmdir "%%D" /s /q 2>nul
            )
        )
    )
    endlocal
)

REM Clean temporary files
echo - Cleaning ALUNO temporary files...
del /F /Q "%ALUNO_PROFILE%\AppData\Local\Temp\*.*" 2>nul
for /d %%p in ("%ALUNO_PROFILE%\AppData\Local\Temp\*") do rmdir "%%p" /s /q 2>nul

echo ALUNO user profile cleaned successfully.

:skip_aluno_profile
echo.

REM ========================================
REM Step 4: Drop databases of projects in WAMP www
REM Must run before www is cleaned, because the .sql files live there
REM ========================================
echo [4/7] Dropping databases of projects in WAMP www...

REM Optional module: without import_database.bat the cleanup just skips this step
if not exist "%~dp0import_database.bat" (
    echo WARNING: import_database.bat not found next to this script. Skipping database cleanup.
    echo.
    goto :after_db_cleanup
)

set "IMPORT_DATABASE_NO_PAUSE=1"
for /d %%P in ("%WAMP_WWW%\*") do call :drop_project_database "%%~fP"
set "IMPORT_DATABASE_NO_PAUSE="

echo Database cleanup step finished.
echo.

:after_db_cleanup

REM ========================================
REM Step 5: Clean WAMP www folder
REM ========================================
echo [5/7] Cleaning WAMP www folder...

if not exist "%WAMP_WWW%" (
    echo ERROR: WAMP www folder not found at %WAMP_WWW%
    echo Please update the WAMP_WWW path in this script.
    pause
    exit /b 1
)

del /F /Q "%WAMP_WWW%\*.*" 2>nul
for /d %%p in ("%WAMP_WWW%\*") do rmdir "%%p" /s /q 2>nul

echo WAMP www folder cleaned successfully.
echo.

REM ========================================
REM Step 6: Sync VS Code extensions
REM ========================================
echo [6/7] Syncing VS Code extensions...

if /I "%SETUP_WAMP_SKIP_EXTENSION_SYNC%"=="1" (
    echo Skipping extension sync.
) else if not exist "%EXTENSION_LIST%" (
    echo WARNING: Extension list not found at %EXTENSION_LIST%. Skipping extension sync.
) else (
    call :sync_extensions
)
echo VS Code extension sync step finished.
echo.

REM ========================================
REM Step 7: Empty the recycle bin
REM ========================================
echo [7/7] Emptying the recycle bin...

if /I "%SETUP_WAMP_SKIP_RECYCLE_BIN%"=="1" (
    echo Skipping recycle bin cleanup.
) else (
    powershell -command "Clear-RecycleBin -Force -ErrorAction SilentlyContinue"
)
echo Recycle bin emptied.
echo.
echo ========================================
echo Cleanup completed successfully!
echo ========================================
echo.
if /I not "%CLEANUP_WAMP_NO_PAUSE%"=="1" pause
exit /b 0

:sync_extensions
powershell -NoProfile -ExecutionPolicy Bypass -Command "& { $ErrorActionPreference = 'Stop'; $extensionList = '%EXTENSION_LIST%'; if (-not (Test-Path -LiteralPath $extensionList)) { Write-Host ('WARNING: Extension list not found at ' + $extensionList + '. Skipping extension sync.'); exit 0 }; if (-not (Get-Command code -ErrorAction SilentlyContinue)) { Write-Host 'WARNING: VS Code CLI (code) not found. Skipping extension sync.'; exit 0 }; $desired = Get-Content -LiteralPath $extensionList | ForEach-Object { $_.Trim() } | Where-Object { $_ -and -not $_.StartsWith('#') } | Sort-Object -Unique; $current = @(code --list-extensions); if ($LASTEXITCODE -ne 0) { Write-Host 'WARNING: Could not list installed extensions. Skipping extension sync.'; exit 0 }; $current = $current | ForEach-Object { $_.Trim() } | Where-Object { $_ } | Sort-Object -Unique; foreach ($ext in $current) { if ($desired -notcontains $ext) { Write-Host ('Uninstalling extension: ' + $ext); code --uninstall-extension $ext --force; if ($LASTEXITCODE -ne 0) { Write-Host ('WARNING: Failed to uninstall ' + $ext + '. Continuing...') } else { Write-Host ('Removed extension: ' + $ext) } } else { Write-Host ('Keeping required extension: ' + $ext) } }; foreach ($ext in $desired) { if ($current -notcontains $ext) { Write-Host ('Installing extension: ' + $ext); code --install-extension $ext; if ($LASTEXITCODE -ne 0) { Write-Host ('WARNING: Failed to install ' + $ext + '. Continuing...') } else { Write-Host ('Installed extension: ' + $ext) } } else { Write-Host ('Extension already installed: ' + $ext) } }; exit 0 }"
exit /b %ERRORLEVEL%

REM ========================================
REM Drop the database of one www project via import_database.bat cleanup
REM A project without .sql (exit code 3) is skipped; other failures only warn,
REM so the file cleanup still runs even if MySQL is not started
REM Usage: call :drop_project_database "C:\wamp64\www\project"
REM ========================================
:drop_project_database
echo - Project: %~nx1
call "%~dp0import_database.bat" "%~1" cleanup
set "DROP_EXIT_CODE=%ERRORLEVEL%"
if "%DROP_EXIT_CODE%"=="0" exit /b 0
if "%DROP_EXIT_CODE%"=="3" exit /b 0
echo   WARNING: Could not drop the database of %~nx1. Continuing...
exit /b 0
