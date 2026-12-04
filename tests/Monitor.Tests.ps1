# Plain assertion tests for the pure logic of Monitor.ps1 (rules and lifetime tracking).
# Run:  powershell -NoProfile -File tests\Monitor.Tests.ps1   (exit code 0 = all passed)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\Monitor.ps1')

$script:failures = 0
function Assert-True {
    param([bool]$Condition, [string]$Name)
    if ($Condition) { Write-Host "PASS  $Name" } else { Write-Host "FAIL  $Name"; $script:failures++ }
}
function New-Entry {
    param([int]$ProcId, [long]$Ticks)
    [pscustomobject]@{ Key = "$ProcId|$Ticks"; Pid = $ProcId; LastSeenUtc = [datetime]::UtcNow }
}
function New-Snapshot {
    param([object[]]$Entries)
    $s = @{}; foreach ($e in $Entries) { $s[$e.Key] = $e }; $s
}

# --- rule matching ---
$index = Build-RuleIndex @(
    @{ Runtime = 'A'; Kind = 'Direct'; Name = 'Ollama.exe' }
    @{ Runtime = 'B'; Kind = 'Supporting'; Name = 'node'; PathLike = '*\.lmstudio\*' }
)
Assert-True ($index.ContainsKey('ollama')) 'names are lowercased and .exe is stripped'
Assert-True ($null -ne (Resolve-Rule $index['ollama'] $null)) 'rule without PathLike matches without a path'
Assert-True ($null -eq (Resolve-Rule $index['node'] $null)) 'PathLike rule needs a path'
Assert-True ($null -eq (Resolve-Rule $index['node'] 'C:\Program Files\nodejs\node.exe')) 'generic node.exe is not flagged'
Assert-True ($null -ne (Resolve-Rule $index['node'] 'C:\Users\a\.lmstudio\x\NODE.exe')) 'node.exe under .lmstudio matches (case-insensitive)'
Assert-True (-not $index.ContainsKey('python')) 'python is not watched'

# --- custom process list (llmProcesses setting) ---
$custom = ConvertTo-Watchlist 'ollama, LM Studio ,,llama-server.exe'
Assert-True ($custom.Count -eq 3) 'blank entries are dropped'
Assert-True ($custom[1].Name -eq 'LM Studio' -and $custom[1].Runtime -eq 'LM Studio' -and $custom[1].Kind -eq 'Direct') 'names are trimmed and kept with spaces'
$customIndex = Build-RuleIndex $custom
Assert-True ($customIndex.ContainsKey('lm studio') -and $customIndex.ContainsKey('llama-server') -and -not $customIndex.ContainsKey('ollama app')) 'custom list replaces the defaults and strips .exe'
Assert-True ((ConvertTo-Watchlist ' , ').Count -eq 0) 'a list without names is empty'

# --- lifetime tracking ---
$tracked = @{}
$a = New-Entry 100 1
$r = Update-Tracking $tracked (New-Snapshot @($a))
Assert-True ($r.Started.Count -eq 1 -and $r.Ended.Count -eq 0) 'new process is discovered once'
$r = Update-Tracking $tracked (New-Snapshot @($a))
Assert-True ($r.Started.Count -eq 0 -and $r.Ended.Count -eq 0) 'still running: no new events'
$r = Update-Tracking $tracked $null
Assert-True ($r.Ended.Count -eq 0 -and $tracked.Count -eq 1) 'failed enumeration does not end anything'
$r = Update-Tracking $tracked (New-Snapshot @())
Assert-True ($r.Ended.Count -eq 1 -and $tracked.Count -eq 0) 'vanished process ends once'
$r = Update-Tracking $tracked (New-Snapshot @())
Assert-True ($r.Ended.Count -eq 0) 'no duplicate end event'

$tracked = @{}
[void](Update-Tracking $tracked (New-Snapshot @((New-Entry 100 1))))
$r = Update-Tracking $tracked (New-Snapshot @((New-Entry 100 2)))
Assert-True ($r.Started.Count -eq 1 -and $r.Ended.Count -eq 1) 'PID reuse (new creation time) is a new instance'

$tracked = @{}
$r = Update-Tracking $tracked (New-Snapshot @((New-Entry 1 1), (New-Entry 2 1)))
Assert-True ($r.Started.Count -eq 2) 'multiple instances tracked separately'

if ($script:failures -gt 0) { Write-Host "$script:failures test(s) failed"; exit 1 }
Write-Host 'All tests passed'
