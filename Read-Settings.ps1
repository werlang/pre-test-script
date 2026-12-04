<#
.SYNOPSIS
    Translates the optional settings.json into NAME=value lines for the batch scripts.

.DESCRIPTION
    setup_session.bat and finish_session.bat run this script and turn every output line
    into an environment variable:

        for /f "usebackq tokens=1* delims==" %%A in (`powershell -File Read-Settings.ps1 -Path settings.json`) do set "%%A=%%B"

    Only the settings present in the file are printed, so a missing setting keeps the
    default of the batch script. Booleans become 1 or 0. A missing file prints nothing.
    On an invalid file the problems go to stderr and the script prints SETTINGS_ERROR=1
    and exits with code 1. See README.md for every setting.
#>
[CmdletBinding()]
param(
    [string]$Path
)

# JSON setting name -> environment variable and expected JSON type.
$SettingDefinitions = @{
    cleanup              = @{ Env = 'CFG_CLEANUP';            Type = 'bool' }
    wampFolder           = @{ Env = 'WAMP_WWW';               Type = 'string' }
    sourceFolder         = @{ Env = 'SOURCE_FOLDER';          Type = 'string' }
    removeMacosJunk      = @{ Env = 'CFG_REMOVE_MACOS_JUNK';  Type = 'bool' }
    startWamp            = @{ Env = 'WAMP_AUTOSTART';         Type = 'bool' }
    importDb             = @{ Env = 'CFG_IMPORT_DB';          Type = 'bool' }
    dbFile               = @{ Env = 'DB_FILE';                Type = 'string' }
    copyProject          = @{ Env = 'CFG_COPY_PROJECT';       Type = 'bool' }
    monitorLocalLlm      = @{ Env = 'CFG_MONITOR_LLM';        Type = 'bool' }
    llmProcesses         = @{ Env = 'CFG_LLM_PROCESSES';      Type = 'string' }
    monitorExternalDrive = @{ Env = 'CFG_MONITOR_DRIVE';      Type = 'bool' }
    openInVscode         = @{ Env = 'CFG_OPEN_VSCODE';        Type = 'bool' }
    copyProjectBack      = @{ Env = 'CFG_COPY_BACK';          Type = 'bool' }
    destinationFolder    = @{ Env = 'CFG_DESTINATION_FOLDER'; Type = 'string' }
}

# Validates the settings JSON text. Returns Variables (env name -> value) and
# Errors/Warnings (message lists). Pure function: it never touches the environment.
function ConvertFrom-SettingsJson {
    param([string]$Json)
    $result = @{ Variables = @{}; Errors = @(); Warnings = @() }

    try { $settings = $Json | ConvertFrom-Json -ErrorAction Stop }
    catch { $result.Errors += "settings.json is not valid JSON: $($_.Exception.Message)"; return $result }
    # [pscustomobject] is an alias of PSObject, which every value matches; use the real type.
    if ($settings -isnot [System.Management.Automation.PSCustomObject]) {
        $result.Errors += 'settings.json must contain a JSON object, like { "cleanup": true }.'
        return $result
    }

    foreach ($property in $settings.PSObject.Properties) {
        $name = $property.Name; $value = $property.Value
        $definition = $SettingDefinitions[$name]
        if (-not $definition) { $result.Warnings += "Unknown setting '$name' ignored."; continue }
        if ($null -eq $value) { continue }   # null means "not set"

        if ($definition.Type -eq 'bool') {
            if ($value -isnot [bool]) { $result.Errors += "Setting '$name' must be true or false."; continue }
            $result.Variables[$definition.Env] = if ($value) { '1' } else { '0' }
            continue
        }

        if ($value -isnot [string]) { $result.Errors += "Setting '$name' must be a string."; continue }
        $text = $value.Trim()
        if (-not $text) { continue }         # an empty string means "not set"
        if ($text.Contains('"')) { $result.Errors += "Setting '$name' cannot contain double quotes."; continue }
        # A file name or a path relative to the project folder (e.g. public/api/banco.sql).
        if ($name -eq 'dbFile' -and ($text -match '(^|[\\/])\.\.([\\/]|$)|^[\\/]|:')) {
            $result.Errors += "Setting 'dbFile' must be a file name or a path inside the project folder."; continue
        }
        if ($name -eq 'llmProcesses' -and -not (($text -split ',') | Where-Object { $_.Trim() })) {
            $result.Errors += "Setting 'llmProcesses' needs at least one process name."; continue
        }
        $result.Variables[$definition.Env] = $text
    }
    $result
}

# =====================================================================
# ENTRY POINT (skipped when dot-sourced by the tests)
# =====================================================================
if ($MyInvocation.InvocationName -ne '.') {
    # settings.json is optional: no file means every default.
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { exit 0 }

    $result = ConvertFrom-SettingsJson (Get-Content -LiteralPath $Path -Raw -Encoding UTF8)
    foreach ($warning in $result.Warnings) { [Console]::Error.WriteLine("WARNING: $warning") }
    if ($result.Errors.Count -gt 0) {
        foreach ($err in $result.Errors) { [Console]::Error.WriteLine("ERROR: $err") }
        Write-Output 'SETTINGS_ERROR=1'
        exit 1
    }
    foreach ($key in $result.Variables.Keys) { Write-Output ('{0}={1}' -f $key, $result.Variables[$key]) }
    exit 0
}
