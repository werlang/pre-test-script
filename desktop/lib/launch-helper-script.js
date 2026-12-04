'use strict';

/**
 * Fixed Windows PowerShell 5.1 helper. Settings paths and the fixed script name
 * arrive through environment variables; the command string itself is constant.
 *
 * After GO, STARTING and EXIT writes are best-effort. A broken stdout pipe must
 * never make the helper release the file lock or mutex while cmd is alive.
 */
const LAUNCH_HELPER_SCRIPT = [
  '$ErrorActionPreference = "Stop"',
  '$settingsPath = $env:SESSIONAPP_SETTINGS_PATH',
  '$workdir = $env:SESSIONAPP_WORKDIR',
  '$scriptName = $env:SESSIONAPP_SCRIPT',
  '$cmdPath = $env:SESSIONAPP_CMD',
  '$mutex = $null',
  '$stream = $null',
  '$acquired = $false',
  '$process = $null',
  'try {',
  '  $mutex = New-Object -TypeName System.Threading.Mutex -ArgumentList @($false, "Local\\SessaoDeProva.Workflow")',
  '  try { $acquired = $mutex.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $acquired = $true }',
  '  if (-not $acquired) { [Console]::Out.WriteLine("BUSY"); [Console]::Out.Flush(); exit 2 }',
  '  $stream = [System.IO.File]::Open($settingsPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)',
  '  [Console]::Out.WriteLine("LOCKED"); [Console]::Out.Flush()',
  '  $line = [Console]::In.ReadLine()',
  '  if ($line -ne "GO") { $stream.Dispose(); $stream = $null; $mutex.ReleaseMutex(); $mutex.Dispose(); $mutex = $null; exit 0 }',
  '  try {',
  '    $process = Start-Process -FilePath $cmdPath -ArgumentList @("/d", "/c", (".\\" + $scriptName)) -WorkingDirectory $workdir -WindowStyle Normal -PassThru',
  '  } catch {',
  '    $message = $_.Exception.Message.Replace("`r", " ").Replace("`n", " ")',
  '    try { [Console]::Out.WriteLine("ERROR:" + $message); [Console]::Out.Flush() } catch { }',
  '    $stream.Dispose(); $stream = $null',
  '    $mutex.ReleaseMutex(); $mutex.Dispose(); $mutex = $null',
  '    exit 3',
  '  }',
  '  try { [Console]::Out.WriteLine("STARTING:" + $process.Id); [Console]::Out.Flush() } catch { }',
  '  $process.WaitForExit()',
  '  $code = $process.ExitCode',
  '  try { [Console]::Out.WriteLine("EXIT:" + $code); [Console]::Out.Flush() } catch { }',
  '  $stream.Dispose(); $stream = $null',
  '  $mutex.ReleaseMutex(); $mutex.Dispose(); $mutex = $null',
  '  exit $code',
  '} catch {',
  '  $message = $_.Exception.Message.Replace("`r", " ").Replace("`n", " ")',
  '  try { [Console]::Out.WriteLine("ERROR:" + $message); [Console]::Out.Flush() } catch { }',
  '  if ($stream) { $stream.Dispose() }',
  '  if ($mutex) { try { $mutex.ReleaseMutex() } catch { }; $mutex.Dispose() }',
  '  exit 3',
  '}'
].join('\n');

module.exports = { LAUNCH_HELPER_SCRIPT };
