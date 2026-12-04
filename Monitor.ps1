<#
.SYNOPSIS
    Records LLM runtime activity and Plug and Play device connections during an assessment.

.DESCRIPTION
    .\Monitor.ps1             Start monitoring (hidden background process).
    .\Monitor.ps1 -SetupDrive E:
                              Mark the physical setup drive as authorized for this session.
    .\Monitor.ps1 -LlmProcesses "ollama,LM Studio"
                              Watch only these process names (comma-separated) instead of the default watchlist.
    .\Monitor.ps1 -NoLlm      Do not watch LLM processes (devices only).
    .\Monitor.ps1 -NoDevices  Do not log device connections (LLM processes only).
    .\Monitor.ps1 -Shutdown   Stop monitoring and copy the session log into the CURRENT directory.
    .\Monitor.ps1 -Shutdown -SessionId <id>
                              Re-export a session that already finished (recovery).

    Records process lifetimes and device metadata. A running runtime does not prove
    inference or misconduct. Same-user files and processes are NOT tamper-proof.
    See MONITOR.md.
#>
[CmdletBinding()]
param(
    [switch]$Shutdown,
    [switch]$Background,   # internal: the detached monitoring process
    [ValidatePattern('^[0-9a-f]{12}$')]
    [string]$SessionId,
    [ValidatePattern('^[A-Za-z]:$')]
    [string]$SetupDrive,
    [string]$LlmProcesses, # comma-separated process names that replace the default $Watchlist
    [switch]$NoLlm,        # do not watch LLM processes
    [switch]$NoDevices     # do not log device connections
)

# =====================================================================
# CONFIGURATION (edit here)
# =====================================================================
$Config = @{
    PollMs              = 500    # scan interval
    DevicePollSeconds   = 2      # interval between Plug and Play snapshots
    HeartbeatSeconds    = 60
    ReadyTimeoutSeconds = 20     # launcher waits this long for the background monitor
    StopTimeoutSeconds  = 30     # shutdown waits this long for the monitor to finish
}

# One rule per process name (case-insensitive, without ".exe").
#   Runtime  : label written to the log
#   Kind     : Direct = the runtime itself, Supporting = helper/backend of a runtime
#   Name     : Get-Process ProcessName (no .exe suffix; wildcards are NOT supported)
#   PathLike : optional -like pattern the executable path must match. Use it for
#              ambiguous names (e.g. node.exe, or "lms.exe" which Intel also ships).
$Watchlist = @(
    # Ollama: ollama.exe (CLI + server + runner), "ollama app.exe" (tray app).
    # ollama_llama_server.exe was the runner binary in older releases.
    @{ Runtime = 'Ollama';    Kind = 'Direct';     Name = 'ollama' }
    @{ Runtime = 'Ollama';    Kind = 'Direct';     Name = 'ollama app' }
    @{ Runtime = 'Ollama';    Kind = 'Supporting'; Name = 'ollama_llama_server' }

    # LM Studio: desktop app, lms CLI and the llmster headless daemon.
    # "llmster" is a best-effort name: confirm it on a real install (see MONITOR.md).
    @{ Runtime = 'LM Studio'; Kind = 'Direct';     Name = 'LM Studio' }
    @{ Runtime = 'LM Studio'; Kind = 'Direct';     Name = 'llmster' }
    @{ Runtime = 'LM Studio'; Kind = 'Supporting'; Name = 'lms';  PathLike = '*\.lmstudio\*' }
    @{ Runtime = 'LM Studio'; Kind = 'Supporting'; Name = 'node'; PathLike = '*\.lmstudio\*' }

    # llama.cpp: official binaries. Add more (e.g. llama-bench) if you need them.
    @{ Runtime = 'llama.cpp'; Kind = 'Direct';     Name = 'llama-server' }
    @{ Runtime = 'llama.cpp'; Kind = 'Direct';     Name = 'llama-cli' }
)

# Turns a comma-separated list of process names into Direct rules; the name is also the
# runtime label. Blank entries are dropped.
function ConvertTo-Watchlist {
    param([string]$Names)
    @($Names -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ } | ForEach-Object {
        @{ Runtime = $_; Kind = 'Direct'; Name = $_ }
    })
}

# Exit codes: 0 ok | 1 no active monitor | 2 already running | 3 watched program already
# running | 4 startup failure | 5 shutdown timeout | 6 monitor died without finishing | 7 export failed

# =====================================================================
# RULE MATCHING
# =====================================================================

# Builds a lowercase name -> rules[] lookup so a scan costs one hash lookup per process.
function Build-RuleIndex {
    param([object[]]$Rules)
    $index = @{}
    foreach ($rule in $Rules) {
        $key = ($rule.Name -replace '\.exe$', '').ToLowerInvariant()
        if (-not $index.ContainsKey($key)) { $index[$key] = @() }
        $index[$key] += $rule
    }
    $index
}

# Picks the first name-matched rule whose optional PathLike also matches. $null if none.
function Resolve-Rule {
    param([object[]]$Rules, [string]$Path)
    foreach ($rule in $Rules) {
        if (-not $rule.PathLike) { return $rule }
        if ($Path -and ($Path -like $rule.PathLike)) { return $rule }
    }
    $null
}

# =====================================================================
# SNAPSHOT AND LIFETIME TRACKING
# =====================================================================

# Returns key -> entry for every running watched process, or $null if the process list
# could not be read (callers must NOT treat $null as "everything exited").
function Get-WatchedSnapshot {
    param([hashtable]$Index = $script:RuleIndex, [hashtable]$Rejected = @{})
    try { $procs = @(Get-Process -ErrorAction Stop) } catch { return $null }
    $found = @{}
    $now = (Get-Date).ToUniversalTime()
    try {
        foreach ($p in $procs) {
            try {
                $rules = $Index[$p.ProcessName.ToLowerInvariant()]
                if (-not $rules) { continue }

                $startUtc = $null
                try { $startUtc = $p.StartTime.ToUniversalTime() } catch { }
                # PID + creation time identifies an instance, so PID reuse is a new instance.
                $key = if ($startUtc) { '{0}|{1}' -f $p.Id, $startUtc.Ticks } else { '{0}|?' -f $p.Id }
                if ($Rejected.ContainsKey($key)) { continue }

                $path = $null
                try { $path = $p.Path } catch { }
                $rule = Resolve-Rule -Rules $rules -Path $path
                if (-not $rule) {
                    if ($Rejected.Count -gt 1000) { $Rejected.Clear() }
                    $Rejected[$key] = $true
                    continue
                }

                $found[$key] = [pscustomobject]@{
                    Key          = $key
                    Runtime      = $rule.Runtime
                    Kind         = $rule.Kind
                    Reason       = $(if ($rule.PathLike) { 'name+path:' + $rule.Name } else { 'name:' + $rule.Name })
                    ProcessName  = $p.ProcessName
                    Pid          = $p.Id
                    CreationUtc  = $startUtc
                    Path         = $path
                    FirstSeenUtc = $now
                    LastSeenUtc  = $now
                }
            } catch {
                # Process exited or denied access while being inspected: expected, keep going.
            }
        }
    } finally {
        foreach ($p in $procs) { $p.Dispose() }
    }
    $found
}

# Compares the tracked instances with the latest snapshot. Mutates $Tracked.
# Started = new instances, Ended = instances that disappeared.
function Update-Tracking {
    param([hashtable]$Tracked, $Present)
    $started = @(); $ended = @()
    if ($null -eq $Present) { return [pscustomobject]@{ Started = $started; Ended = $ended } }

    $now = (Get-Date).ToUniversalTime()
    foreach ($key in $Present.Keys) {
        if ($Tracked.ContainsKey($key)) { $Tracked[$key].LastSeenUtc = $now }
        else { $Tracked[$key] = $Present[$key]; $started += $Present[$key] }
    }
    foreach ($key in @($Tracked.Keys)) {
        if (-not $Present.ContainsKey($key)) { $ended += $Tracked[$key]; $Tracked.Remove($key) }
    }
    [pscustomobject]@{ Started = $started; Ended = $ended }
}

# =====================================================================
# STORAGE, ACLS, MUTEXES
# =====================================================================

function Get-RootDir { Join-Path $env:LOCALAPPDATA 'LlmMonitor' }

function Get-UserSid { [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value }

# The current user, SYSTEM and Administrators only.
function Get-AllowedSids { @((Get-UserSid), 'S-1-5-18', 'S-1-5-32-544') }

function Initialize-Storage {
    $root = Get-RootDir
    $isNew = -not (Test-Path -LiteralPath $root)
    if ($isNew) {
        [void](New-Item -ItemType Directory -Path $root -Force)
        $acl = Get-Acl -LiteralPath $root
        $acl.SetAccessRuleProtection($true, $false)
        foreach ($rule in @($acl.Access)) { [void]$acl.RemoveAccessRule($rule) }
        foreach ($sid in Get-AllowedSids) {
            $who = New-Object System.Security.Principal.SecurityIdentifier($sid)
            $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule(
                $who, 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow')))
        }
        Set-Acl -LiteralPath $root -AclObject $acl
    }
    foreach ($dir in @((Join-Path $root 'logs'), (Join-Path $root 'state'))) {
        if (-not (Test-Path -LiteralPath $dir)) { [void](New-Item -ItemType Directory -Path $dir -Force) }
    }
}

function Get-SessionPaths {
    param([string]$Id)
    $state = Join-Path (Get-RootDir) 'state'
    @{
        State = Join-Path $state "$Id.state.json"
        Stop  = Join-Path $state "$Id.stop"
        Done  = Join-Path $state "$Id.done.json"
        Ready = Join-Path $state "$Id.ready"
        Error = Join-Path $state "$Id.error.txt"
    }
}

# Writes through a temp file so readers never see a half-written file.
function Write-JsonFile {
    param([string]$Path, $Object)
    $tmp = "$Path.tmp"
    [System.IO.File]::WriteAllText($tmp, ($Object | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding($false)))
    Move-Item -LiteralPath $tmp -Destination $Path -Force
}

# Per-user named mutex (Global\ + SID) restricted to the allowed principals.
function New-MonitorMutex {
    param([string]$Purpose)
    $security = New-Object System.Security.AccessControl.MutexSecurity
    foreach ($sid in Get-AllowedSids) {
        $who = New-Object System.Security.Principal.SecurityIdentifier($sid)
        $security.AddAccessRule((New-Object System.Security.AccessControl.MutexAccessRule($who, 'FullControl', 'Allow')))
    }
    $created = $false
    New-Object System.Threading.Mutex($false, ('Global\LlmMonitor-{0}-{1}' -f $Purpose, (Get-UserSid)), [ref]$created, $security)
}

# WaitOne that treats a mutex abandoned by a crashed owner as acquired.
function Wait-Mutex {
    param([System.Threading.Mutex]$Mutex, [int]$TimeoutMs)
    try { return $Mutex.WaitOne($TimeoutMs) }
    catch [System.Threading.AbandonedMutexException] { return $true }
}

# =====================================================================
# SESSION LOOKUP
# =====================================================================

function Test-MonitorAlive {
    param($State)
    try {
        $p = Get-Process -Id $State.Pid -ErrorAction Stop
        try { return ($p.StartTime.ToUniversalTime().Ticks -eq [long]$State.ProcessStartTicks) }
        finally { $p.Dispose() }   # PID reuse: the start time must match too
    } catch { return $false }
}

# Newest session whose monitor process is alive and not finished. Dead sessions
# (crash, logoff) are renamed *.stale; their logs are never deleted.
function Get-ActiveSession {
    $dir = Join-Path (Get-RootDir) 'state'
    $active = $null
    foreach ($file in Get-ChildItem -LiteralPath $dir -Filter '*.state.json' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending) {
        try { $state = Get-Content -LiteralPath $file.FullName -Raw -Encoding UTF8 | ConvertFrom-Json } catch { continue }
        $paths = Get-SessionPaths $state.SessionId
        if (Test-Path -LiteralPath $paths.Done) { continue }
        if (Test-MonitorAlive $state) { if (-not $active) { $active = $state } }
        else { Move-Item -LiteralPath $file.FullName -Destination ($file.FullName + '.stale') -Force -ErrorAction SilentlyContinue }
    }
    $active
}

# =====================================================================
# BACKGROUND MONITOR
# =====================================================================

function Write-LogEvent {
    param($Mon, [string]$Type, [hashtable]$Fields = @{})
    $e = [ordered]@{
        timestampUtc = (Get-Date).ToUniversalTime().ToString('o')
        sessionId    = $Mon.SessionId
        eventType    = $Type
    }
    foreach ($k in $Fields.Keys) { if ($null -ne $Fields[$k]) { $e[$k] = $Fields[$k] } }
    # -Compress yields exactly one line; control characters in strings are escaped.
    $Mon.Writer.WriteLine(($e | ConvertTo-Json -Compress -Depth 4))
}

function Format-Utc { param($Date) if ($Date) { ([datetime]$Date).ToUniversalTime().ToString('o') } }

# Optional details, fetched once per discovered process only. Never throws.
function Get-ProcessDetails {
    param($Mon, $Entry)
    $d = @{ ParentPid = $null; CreationUtc = $Entry.CreationUtc }
    try {
        $cim = Get-CimInstance -ClassName Win32_Process -Filter ('ProcessId={0}' -f $Entry.Pid) -Property ParentProcessId, CreationDate -ErrorAction Stop
        if ($cim) {
            $d.ParentPid = $cim.ParentProcessId
            if (-not $d.CreationUtc -and $cim.CreationDate) { $d.CreationUtc = $cim.CreationDate.ToUniversalTime() }
        }
    } catch { }
    if ($Entry.Path) {
        if (-not $Mon.VersionCache.ContainsKey($Entry.Path)) {
            $info = $null
            try { $info = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($Entry.Path) } catch { }
            $Mon.VersionCache[$Entry.Path] = $info
        }
        $v = $Mon.VersionCache[$Entry.Path]
        if ($v) {
            $d.ProductName = $v.ProductName; $d.FileDescription = $v.FileDescription
            $d.OriginalFilename = $v.OriginalFilename; $d.FileVersion = $v.FileVersion
        }
    }
    $d
}

function Get-ProcessFields {
    param($Mon, $Entry)
    $d = $Entry.Details
    @{
        runtime = $Entry.Runtime; kind = $Entry.Kind; matchReason = $Entry.Reason
        processName = $Entry.ProcessName; pid = $Entry.Pid; parentPid = $d.ParentPid
        creationTimeUtc = (Format-Utc $d.CreationUtc)
        creationTimeSource = $(if ($d.CreationUtc) { 'os' } else { 'unavailable' })
        firstSeenUtc = (Format-Utc $Entry.FirstSeenUtc)
        path = $Entry.Path; productName = $d.ProductName; fileDescription = $d.FileDescription
        originalFilename = $d.OriginalFilename; fileVersion = $d.FileVersion
    }
}

# One polling pass: snapshot, diff, log. A failed snapshot is logged, never read as exits.
function Invoke-Scan {
    param($Mon)
    $snapshot = Get-WatchedSnapshot -Rejected $Mon.Rejected
    if ($null -eq $snapshot) {
        if (-not $Mon.EnumFailing) {
            Write-LogEvent $Mon 'coverage_gap' @{ message = 'Process enumeration failed; exits cannot be observed until it recovers.' }
            $Mon.EnumFailing = $true
        }
        return
    }
    $Mon.EnumFailing = $false

    $changes = Update-Tracking -Tracked $Mon.Tracked -Present $snapshot
    foreach ($entry in $changes.Started) {
        $entry | Add-Member -NotePropertyName Details -NotePropertyValue (Get-ProcessDetails $Mon $entry)
        Write-LogEvent $Mon 'watched_process_discovered' (Get-ProcessFields $Mon $entry)
    }
    foreach ($entry in $changes.Ended) {
        $fields = Get-ProcessFields $Mon $entry
        $fields.lastSeenUtc = Format-Utc $entry.LastSeenUtc
        $fields.disappearanceObservedUtc = Format-Utc (Get-Date)
        $fields.exitTimeExact = $false   # polling cannot know the real exit time
        Write-LogEvent $Mon 'watched_process_gone' $fields
    }
}

# Returns a physical device's PnP container ID when Windows supplies one.
function Get-DeviceContainerId {
    param([string]$InstanceId)

    try {
        $property = Get-PnpDeviceProperty -InstanceId $InstanceId -KeyName 'DEVPKEY_Device_ContainerId' -ErrorAction Stop
        $containerId = [guid]::Empty
        if (-not [guid]::TryParse([string]$property.Data, [ref]$containerId)) { return }
        # The shared system container must never authorize unrelated devices.
        if ($containerId -ne [guid]::Empty -and $containerId -ne [guid]'00000000-0000-0000-ffff-ffffffffffff') {
            return $containerId
        }
    } catch { }
}

# Resolve the setup letter once, while the drive is mounted. A later device
# reusing that letter must still match the original PnP identity.
function Get-SetupDevice {
    param([string]$Drive)

    if (-not $Drive) { return }
    try {
        $volume = Get-CimInstance -ClassName Win32_LogicalDisk -Filter ("DeviceID='{0}'" -f $Drive) -ErrorAction Stop
        if (-not $volume) { return }
        $disks = @($volume |
            Get-CimAssociatedInstance -Association Win32_LogicalDiskToPartition -ErrorAction Stop |
            Get-CimAssociatedInstance -Association Win32_DiskDriveToDiskPartition -ErrorAction Stop |
            Sort-Object -Property DeviceID -Unique)
        if ($disks.Count -ne 1 -or -not $disks[0].PNPDeviceID) { return }

        $instanceId = $disks[0].PNPDeviceID
        @{
            InstanceId = $instanceId
            ContainerId = Get-DeviceContainerId $instanceId
        }
    } catch { }
}

# Log new PnP instance IDs against the last successful snapshot. The first
# snapshot is a baseline, which includes the drive used to start the exam.
function Invoke-DeviceScan {
    param($Mon)

    try {
        $devices = @(Get-PnpDevice -PresentOnly -ErrorAction Stop)
    } catch {
        if (-not $Mon.DeviceEnumFailing) {
            Write-LogEvent $Mon 'coverage_gap' @{
                scope = 'devices'
                message = 'Plug and Play enumeration failed; device connections may be missed until it recovers.'
            }
            $Mon.DeviceEnumFailing = $true
        }
        return
    }
    $Mon.DeviceEnumFailing = $false

    $present = @{}
    foreach ($device in $devices) {
        $id = $device.InstanceId
        if (-not $id -or $present.ContainsKey($id)) { continue }
        $present[$id] = $true
        if ($null -ne $Mon.PresentDevices -and -not $Mon.PresentDevices.ContainsKey($id)) {
            $whitelisted = $false
            if ($Mon.SetupDevice) {
                $whitelisted = $id -eq $Mon.SetupDevice.InstanceId -or (
                    $Mon.SetupDevice.ContainerId -and (Get-DeviceContainerId $id) -eq $Mon.SetupDevice.ContainerId
                )
            }
            Write-LogEvent $Mon 'device_connected' @{
                deviceInstanceId = $id
                deviceName       = $device.FriendlyName
                deviceClass      = $device.Class
                whitelisted      = $whitelisted
            }
        }
    }
    $Mon.PresentDevices = $present
}

# Runs the detached monitor with an optional authorized setup drive. Returns an exit code.
function Start-Monitoring {
    param([string]$Id, [string]$Drive)
    $WarningPreference = 'SilentlyContinue'; $ProgressPreference = 'SilentlyContinue'
    if ($NoDevices) { $Drive = $null }   # no device monitoring, so no setup drive to whitelist
    $paths = Get-SessionPaths $Id
    $instance = New-MonitorMutex 'Instance'
    $haveInstance = $false; $mon = $null; $reason = 'stop-requested'; $ready = $false
    try {
        $haveInstance = Wait-Mutex $instance 0
        if (-not $haveInstance) { throw 'Another monitor is already running for this user.' }

        $startUtc = (Get-Date).ToUniversalTime()
        $logPath = Join-Path (Join-Path (Get-RootDir) 'logs') ('{0:yyyyMMddTHHmmssZ}_{1}.jsonl' -f $startUtc, $Id)
        $stream = New-Object System.IO.FileStream($logPath, 'CreateNew', 'Write', 'Read')
        $writer = New-Object System.IO.StreamWriter($stream, (New-Object System.Text.UTF8Encoding($false)))
        $writer.AutoFlush = $true; $writer.NewLine = "`n"
        $mon = @{
            SessionId = $Id; Writer = $writer; Tracked = @{}; Rejected = @{}; VersionCache = @{}
            EnumFailing = $false; LastError = $null
            PresentDevices = $null; DeviceEnumFailing = $false
            SetupDevice = Get-SetupDevice $Drive
        }

        $self = [System.Diagnostics.Process]::GetCurrentProcess()
        Write-JsonFile $paths.State @{
            SessionId = $Id; Pid = $self.Id; ProcessStartTicks = $self.StartTime.ToUniversalTime().Ticks
            StartUtc = $startUtc.ToString('o'); LogPath = $logPath
        }
        Write-LogEvent $mon 'session_start' @{
            user = $env:USERNAME; computer = $env:COMPUTERNAME; pid = $self.Id
            pollMs = $Config.PollMs; sessionStartUtc = $startUtc.ToString('o')
            devicePollSeconds = $Config.DevicePollSeconds
            monitorLlm = -not $NoLlm; monitorDevices = -not $NoDevices
            setupDeviceInstanceId = $mon.SetupDevice.InstanceId
        }
        if ($Drive -and -not $mon.SetupDevice) {
            Write-LogEvent $mon 'coverage_gap' @{
                scope = 'setup_device_whitelist'
                message = 'Could not identify the physical setup drive; no devices are whitelisted.'
            }
        }

        # Capture both baselines before the launcher lets the assessment proceed.
        if (-not $NoLlm) { Invoke-Scan $mon }
        if (-not $NoDevices) { Invoke-DeviceScan $mon }
        Set-Content -LiteralPath $paths.Ready -Value $Id -Encoding ASCII
        $ready = $true

        $heartbeat = [System.Diagnostics.Stopwatch]::StartNew()
        $devicePoll = [System.Diagnostics.Stopwatch]::StartNew()
        while (-not (Test-Path -LiteralPath $paths.Stop)) {
            try {
                if (-not $NoLlm) { Invoke-Scan $mon }
                if (-not $NoDevices -and $devicePoll.Elapsed.TotalSeconds -ge $Config.DevicePollSeconds) {
                    $devicePoll.Restart()
                    Invoke-DeviceScan $mon
                }
                if ($heartbeat.Elapsed.TotalSeconds -ge $Config.HeartbeatSeconds) {
                    Write-LogEvent $mon 'heartbeat' @{ trackedProcesses = $mon.Tracked.Count }
                    $heartbeat.Restart()
                }
            } catch {
                if ($mon.LastError -ne $_.Exception.Message) {   # do not flood the log
                    $mon.LastError = $_.Exception.Message
                    try { Write-LogEvent $mon 'monitor_error' @{ message = $mon.LastError } } catch { }
                }
            }
            Start-Sleep -Milliseconds $Config.PollMs
        }
    } catch {
        $reason = 'error'
        if (-not $ready) { Set-Content -LiteralPath $paths.Error -Value $_.Exception.Message -Encoding UTF8 }
        elseif ($mon) { try { Write-LogEvent $mon 'monitor_error' @{ message = $_.Exception.Message } } catch { } }
    } finally {
        if ($mon) {
            try {
                # Still-running processes are reported as such, never as exited.
                foreach ($entry in $mon.Tracked.Values) {
                    $f = Get-ProcessFields $mon $entry
                    $f.lastSeenUtc = Format-Utc $entry.LastSeenUtc
                    Write-LogEvent $mon 'watched_process_running_at_end' $f
                }
                Write-LogEvent $mon 'session_end' @{ reason = $reason }
            } catch { }
            $mon.Writer.Dispose()      # flushes and closes the log
            if ($ready) {              # the acknowledgment shutdown waits for
                Write-JsonFile $paths.Done @{ SessionId = $Id; LogPath = $logPath; StartUtc = $startUtc.ToString('o'); Reason = $reason }
            }
        }
        if ($haveInstance) { $instance.ReleaseMutex() }
        $instance.Dispose()
    }
    if ($reason -eq 'error') { return 4 } else { return 0 }
}

# =====================================================================
# LAUNCHER (default command)
# =====================================================================

function Show-Message {
    param([string]$Text, [string]$Icon = 'Warning')
    Write-Host $Text
    try {
        Add-Type -AssemblyName System.Windows.Forms
        $owner = New-Object System.Windows.Forms.Form
        $owner.TopMost = $true
        try {
            [void][System.Windows.Forms.MessageBox]::Show($owner, $Text, 'LLM Monitor', 'OK', $Icon)
        } finally {
            $owner.Dispose()
        }
    } catch { }
}

function Invoke-Launch {
    Initialize-Storage
    $startup = New-MonitorMutex 'Startup'
    $heldStartup = $false
    try {
        # Held until the background monitor is ready, so concurrent launches queue up.
        $heldStartup = Wait-Mutex $startup 15000
        if (-not $heldStartup) { Show-Message 'Another start is in progress. Try again in a moment.'; return 4 }

        $instance = New-MonitorMutex 'Instance'
        try {
            $free = Wait-Mutex $instance 0
            if ($free) { $instance.ReleaseMutex() }
        } finally { $instance.Dispose() }
        if (-not $free) { Show-Message 'The monitor is already running for this user.' 'Information'; return 2 }
        [void](Get-ActiveSession)   # marks leftovers of crashed sessions as stale

        if (-not $NoLlm) {
            $snapshot = Get-WatchedSnapshot
            if ($null -eq $snapshot) { Show-Message 'Could not read the process list. Monitor not started.' 'Error'; return 4 }
            if ($snapshot.Count -gt 0) {
                $lines = $snapshot.Values | Sort-Object Runtime, Pid | ForEach-Object { '{0}: {1}.exe (PID {2})' -f $_.Runtime, $_.ProcessName, $_.Pid }
                Show-Message ("These programs are running and must be closed:`n`n{0}`n`nClose them and start the monitor again." -f ($lines -join "`n"))
                return 3
            }
        }

        $id = [guid]::NewGuid().ToString('N').Substring(0, 12)
        $paths = Get-SessionPaths $id
        # Quote the script path: it may contain spaces (e.g. a flash drive label).
        $argList = @('-NoProfile', '-WindowStyle', 'Hidden', '-File', ('"{0}"' -f $PSCommandPath), '-Background', '-SessionId', $id)
        if ($SetupDrive) { $argList += @('-SetupDrive', $SetupDrive) }
        if ($LlmProcesses) { $argList += @('-LlmProcesses', ('"{0}"' -f $LlmProcesses)) }   # quoted: names can have spaces
        if ($NoLlm) { $argList += '-NoLlm' }
        if ($NoDevices) { $argList += '-NoDevices' }
        # Set WorkingDirectory off the flash drive so it can be safely ejected after setup.
        $proc = Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList $argList -WorkingDirectory (Get-RootDir) -WindowStyle Hidden -PassThru

        $deadline = (Get-Date).AddSeconds($Config.ReadyTimeoutSeconds)
        while (-not (Test-Path -LiteralPath $paths.Ready)) {
            if ((Test-Path -LiteralPath $paths.Error) -or $proc.HasExited -or ((Get-Date) -gt $deadline)) {
                $detail = if (Test-Path -LiteralPath $paths.Error) { Get-Content -LiteralPath $paths.Error -Raw } else { 'No ready signal from the background monitor.' }
                Show-Message ("Monitor failed to start:`n{0}" -f $detail) 'Error'
                return 4
            }
            Start-Sleep -Milliseconds 200
        }
        Write-Host ('Monitor started (session {0}).' -f $id)
        return 0
    } catch {
        Show-Message ("Monitor failed to start:`n{0}" -f $_.Exception.Message) 'Error'
        return 4
    } finally {
        if ($heldStartup) { $startup.ReleaseMutex() }
        $startup.Dispose()
    }
}

# =====================================================================
# SHUTDOWN AND EXPORT
# =====================================================================

# Copies the finished log into $Destination without overwriting anything.
function Export-Log {
    param($Done, [string]$Destination)
    $stamp = ([datetime]$Done.StartUtc).ToUniversalTime().ToString('yyyyMMddTHHmmssZ')
    $base = 'LlmMonitor_{0}_{1}' -f $stamp, $Done.SessionId
    $target = Join-Path $Destination ($base + '.jsonl')
    $n = 2
    while (Test-Path -LiteralPath $target) { $target = Join-Path $Destination ('{0}_{1}.jsonl' -f $base, $n); $n++ }
    [System.IO.File]::Copy($Done.LogPath, $target, $false)
    if ((Get-Item -LiteralPath $target).Length -ne (Get-Item -LiteralPath $Done.LogPath).Length) { throw 'Copied file size differs from the original.' }
    $target
}

function Invoke-Shutdown {
    param([string]$Id)
    # The export goes to the caller's directory, captured before anything else.
    $destination = (Get-Location).ProviderPath
    Initialize-Storage

    if (-not $Id) {
        $active = Get-ActiveSession
        if (-not $active) { Write-Host 'No active monitor for this user. Nothing exported.'; return 1 }
        $Id = $active.SessionId
    }
    $paths = Get-SessionPaths $Id

    if (-not (Test-Path -LiteralPath $paths.Done)) {
        if (-not (Test-Path -LiteralPath $paths.State)) { Write-Host "Session $Id not found."; return 1 }
        $state = Get-Content -LiteralPath $paths.State -Raw -Encoding UTF8 | ConvertFrom-Json
        Set-Content -LiteralPath $paths.Stop -Value 'stop' -Encoding ASCII   # graceful request, never a kill
        Write-Host "Stop requested for session $Id. Waiting for the monitor to finish..."
        $deadline = (Get-Date).AddSeconds($Config.StopTimeoutSeconds)
        while (-not (Test-Path -LiteralPath $paths.Done)) {
            if (-not (Test-MonitorAlive $state)) { Start-Sleep -Milliseconds 500; break }
            if ((Get-Date) -gt $deadline) {
                Write-Host "Timed out after $($Config.StopTimeoutSeconds)s. The monitor was NOT killed. Log so far: $($state.LogPath)"
                return 5
            }
            Start-Sleep -Milliseconds 200
        }
        if (-not (Test-Path -LiteralPath $paths.Done)) {
            Write-Host "The monitor exited without confirming. Original log: $($state.LogPath)"
            return 6
        }
    }

    $done = Get-Content -LiteralPath $paths.Done -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($done.SessionId -ne $Id) { Write-Host 'Acknowledgment does not match the session.'; return 6 }
    try {
        $exported = Export-Log -Done $done -Destination $destination
    } catch {
        Write-Host "Export failed: $($_.Exception.Message)"
        Write-Host "Original log (kept): $($done.LogPath)"
        Write-Host "Retry from the target folder:  .\Monitor.ps1 -Shutdown -SessionId $Id"
        return 7
    }
    Write-Host "Log exported to: $exported"
    Write-Host "Original log kept at: $($done.LogPath)"
    return 0
}

# =====================================================================
# ENTRY POINT (skipped when dot-sourced by the tests)
# =====================================================================
if ($NoLlm) { $Watchlist = @() }
elseif ($LlmProcesses) {
    $custom = ConvertTo-Watchlist $LlmProcesses
    if ($custom.Count -gt 0) { $Watchlist = $custom }
}
$script:RuleIndex = Build-RuleIndex $Watchlist

# Takes the last output value: a stray pipeline value must never become the exit code.
function Get-ExitCode { param($Result) [int](@($Result)[-1]) }

if ($MyInvocation.InvocationName -ne '.') {
    if ($Background) { exit (Get-ExitCode (Start-Monitoring -Id $SessionId -Drive $SetupDrive)) }
    elseif ($Shutdown) { exit (Get-ExitCode (Invoke-Shutdown -Id $SessionId)) }
    else { exit (Get-ExitCode (Invoke-Launch)) }
}
