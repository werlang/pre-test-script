# Monitor.ps1 — LLM runtime and device monitor

Records when **Ollama**, **LM Studio** or **llama.cpp** processes are running during a test and when Windows detects a newly present Plug and Play device, such as a USB flash drive, an external drive or a phone. The log records process presence and device connections. Students must be told about the monitoring through the assessment procedure.

Runs as a standard user on built-in Windows PowerShell 5.1. No services, scheduled tasks or startup entries. It never kills monitored programs and never captures prompts, screens, keystrokes, command lines or memory.

## Flow in this project

| When | Script | What happens |
|------|--------|--------------|
| Test start | `setup_session.bat` (step 4) | Runs `Monitor.ps1` with the drive letter of the setup script. If a watched program is already running, a dialog lists it; close it and press a key to retry. Otherwise a hidden background monitor starts. `settings.json` decides what is monitored (see below). |
| Test end | `finish_session.bat` (step 4) | After the project is copied, runs `Monitor.ps1 -Shutdown` from the copied project folder, so the log lands **inside the project folder** on the pendrive (next to the script when `copyProjectBack` is `false`). Then cleanup runs. |

Manual use: `.\Monitor.ps1` and `.\Monitor.ps1 -Shutdown` (export goes to the **current directory**). Start with `.\Monitor.ps1 -SetupDrive E:` to identify the authorized setup drive in a manual session. Set `SETUP_WAMP_SKIP_MONITOR=1` to skip the monitor in setup.

## Settings

`setup_session.bat` turns the `settings.json` keys into `Monitor.ps1` options (see the README for the whole file):

| `settings.json` | Default | `Monitor.ps1` option |
|-----------------|---------|----------------------|
| `monitorLocalLlm: false` | `true` | `-NoLlm`: no process scan and no "close these programs" check; `session_start` logs `monitorLlm: false` |
| `llmProcesses: "ollama,LM Studio"` | built-in `$Watchlist` | `-LlmProcesses`: these names (comma-separated, no `.exe`, no wildcards) replace the whole watchlist. Each is a `Direct` rule and its own runtime label |
| `monitorExternalDrive: false` | `true` | `-NoDevices` (and no `-SetupDrive`): no device scan; `session_start` logs `monitorDevices: false` |

With both monitoring flags `false` the scripts neither start nor stop the monitor.

## Execution policy

The batch files call `powershell -NoProfile -ExecutionPolicy Bypass -File ...`. That only affects that process; it changes no machine policy. If the institution enforces a policy through Group Policy (e.g. AllSigned), the flag is ignored and the script must be signed or allowed by IT. The background monitor inherits the launcher's policy.

## Watchlist

Edit `$Watchlist` at the top of `Monitor.ps1`, or pass `-LlmProcesses` (`llmProcesses` in `settings.json`) to replace it for one session. Matching is by process name (case-insensitive, no `.exe`); ambiguous names use `PathLike`. `Kind` is `Direct` (the runtime) or `Supporting` (helper). Current rules:

- Ollama: `ollama`, `ollama app`, `ollama_llama_server` (older runner)
- LM Studio: `LM Studio`, `llmster`, plus `lms` and `node` only when under `...\.lmstudio\...`
- llama.cpp: `llama-server`, `llama-cli`

> `llmster` is unconfirmed: it comes from LM Studio docs but was not checked on a real install. Install each runtime once, list its processes with `Get-Process | Select Name, Path`, and adjust.

## Logs

- Active logs and state: `%LOCALAPPDATA%\LlmMonitor\logs\<start>_<sessionId>.jsonl` (state in `...\state\`), restricted to the user, SYSTEM and Administrators. Old sessions are never deleted.
- Export name: `LlmMonitor_<startUtc>_<sessionId>.jsonl`; existing files are never overwritten; the original is kept.

One JSON object per line (UTF-8). Events include `session_start`, `watched_process_discovered`, `watched_process_gone`, `watched_process_running_at_end`, `device_connected`, `coverage_gap`, `monitor_error`, `heartbeat` and `session_end`.

```json
{"timestampUtc":"2026-11-30T18:05:01.2Z","sessionId":"3f9a1c07b2de","eventType":"watched_process_discovered","runtime":"Ollama","kind":"Direct","matchReason":"name:ollama","processName":"ollama","pid":4321,"parentPid":1200,"creationTimeUtc":"2026-11-30T18:05:00.9Z","creationTimeSource":"os","path":"C:\\Users\\aluno\\AppData\\Local\\Programs\\Ollama\\ollama.exe"}
{"timestampUtc":"2026-11-30T18:40:10.5Z","sessionId":"3f9a1c07b2de","eventType":"watched_process_gone","processName":"ollama","pid":4321,"lastSeenUtc":"2026-11-30T18:40:10.0Z","disappearanceObservedUtc":"2026-11-30T18:40:10.5Z","exitTimeExact":false}
```

Creation time is the real OS value when readable. Exit times are **observations** (about 500 ms resolution), never exact.

The first successful device scan establishes the baseline. Each `device_connected` event includes the observation time, the Windows device instance ID and the name and class when available. The Monitor collects device metadata only. A `coverage_gap` with `scope: "devices"` indicates that device enumeration failed.

The Monitor resolves the physical setup drive at the start of the session. When that drive is removed and reconnected to run `finish_session.bat`, its connection events carry `whitelisted: true` if the Windows device instance ID or physical device container matches the setup drive. Drive letter changes do not affect this match. Other events carry `whitelisted: false`, including entries that Windows cannot associate with the authorized drive. If the setup drive cannot be resolved at startup, a `coverage_gap` with `scope: "setup_device_whitelist"` is written.

```json
{"timestampUtc":"2026-11-30T18:50:21.0Z","sessionId":"3f9a1c07b2de","eventType":"device_connected","deviceInstanceId":"USBSTOR\\DISK&VEN_GENERIC&PROD_FLASH_DISK\\1234&0","deviceName":"Generic Flash Disk USB Device","deviceClass":"DiskDrive","whitelisted":true}
```

## Recovery

Exit codes: 0 ok, 1 no active monitor, 2 already running, 3 watched program running, 4 startup failure, 5 stop timeout, 6 monitor died without finishing, 7 export failed.

- Export failed: the message shows the original log path. From the target folder run `.\Monitor.ps1 -Shutdown -SessionId <id>`.
- Monitor from an old test still running: run `.\Monitor.ps1 -Shutdown` (from any folder) to finish and export it.
- Crash or logoff: the log has no `session_end`; the next start marks the session stale and keeps the log.
- The monitor is never force-killed. On timeout, the log so far is still on disk.

## Limitations

- Process scans target a 500 ms interval. Short-lived processes can be missed, especially while a device scan is running.
- Device scans run about every 2 seconds. A connection and removal between scans can be missed. One physical device can appear as several Plug and Play entries. Windows can also report virtual devices or devices reactivated by the system.
- Path, version and parent PID are optional and may be unreadable (access denied); events are still logged without them.
- Renamed or custom binaries, WSL and containers are **not detected**. Windows-side forwarders are not covered either.
- Same-account tampering: a student can stop the monitor or edit its files. This is evidence, not proof.
- The script is read from the pendrive when it starts and runs with its working directory under `%LOCALAPPDATA%\LlmMonitor`, so the pendrive can be safely ejected once setup finishes.

## Tests

`tests/Monitor.Tests.ps1` covers rule matching, the custom process list and lifetime tracking (discovery once, exit once, PID reuse, failed enumeration). Run: `powershell -NoProfile -File tests\Monitor.Tests.ps1`.

**Status:** these tests passed on PowerShell 7 in Linux. Session coordination, mutexes, ACLs, hidden launch and export were **code-reviewed only, not run on Windows**. Run the checklist below before relying on it.

## Manual Windows checklist (standard, non-admin user)

- [ ] Watched app already running at start: dialog lists runtime, name and PID; no session starts.
- [ ] Clean start, then close the terminal: no window remains; `powershell.exe` is in Task Manager.
- [ ] Launch, close and relaunch each runtime (Ollama, LM Studio, llama-server/cli): one discovered and one gone event each.
- [ ] Several instances at once: each tracked separately.
- [ ] Start via `setup_session.bat` on the assessment flash drive. Remove the drive and wait a few seconds. Insert a second flash drive, then reconnect the assessment drive and run `finish_session.bat`. Verify that the exported log marks the assessment drive `whitelisted: true` and the second drive `whitelisted: false`, including when the second drive receives the original drive letter.
- [ ] `-Shutdown` from a different folder: log exported there; original kept.
- [ ] Script path with spaces (e.g. `E:\My Drive\pre-test`).
- [ ] Second `Monitor.ps1` while running: "already running" (code 2). Two simultaneous `-Shutdown`: both succeed.
- [ ] Export to a read-only folder: failure message, original kept, recovery command works.
- [ ] Kill the monitor from Task Manager, start again: stale session handled, old log kept.
- [ ] Full flow: `setup_session.bat`, launch a runtime, `finish_session.bat`: log inside the copied project folder.
- [ ] `settings.json` with `monitorLocalLlm: false`: launching Ollama is not logged and does not block the start; device events still are. With `monitorExternalDrive: false`: the reverse.
- [ ] `settings.json` with `llmProcesses: "notepad"`: opening Notepad is logged (and blocks the start if open), Ollama is not watched.

## References

- Ollama: https://docs.ollama.com/windows and https://github.com/ollama/ollama
- LM Studio: https://lmstudio.ai/docs (app, `lms` CLI, llmster)
- llama.cpp: https://github.com/ggml-org/llama.cpp
- Windows Plug and Play inventory: [Get-PnpDevice -PresentOnly](https://learn.microsoft.com/en-us/powershell/module/pnpdevice/get-pnpdevice?view=windowsserver2025-ps#-presentonly)
