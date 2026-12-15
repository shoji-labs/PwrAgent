---
name: pwsh-background-jobs
description: "Read before running anything that may take over 10 s through mcp__Pwsh__Exec - builds, installs, downloads, tests, network calls, polling. Run it with Exec background=true and collect it with Wait / Jobs; never leave the session and never Start-Sleep loops."
---

# Long work runs as session jobs

A foreground `Exec` stops at 10 s by default. Anything longer, and every network
call, starts as a job; never raise `timeoutSeconds` to wait it out, because a
stalled call holds the session and every agent queued behind it.

```
Exec  code: "& 'C:\scratch\Install-Thing.ps1' -Verbose"  background: true  name: Install
Jobs                                   # states
Wait  name: Install  timeoutSeconds: 60
${InstallResults}                      # the output, once finished
```

- **The job's pipeline is its only output**, in `${<Name>Results}`. A
  `$global:x = ...` inside the job is lost. Emit the objects; filter them later.
- **Session values go in with `${using:name}`.**
- **Run scripts as `code: "& <path> -Param v"`**: `file=` with `background`
  drops `param()` defaults.
- **`Wait` under ~100 s, and never while a GUI or the user may need you.** It
  holds the only session; check with `Jobs` and answer the user between checks.
- **Progress from the script's own log file** (`Get-Content $log -Tail 3`), set up
  before starting; see **long-running-scripts**. No `Start-Sleep` loops.
- **`ssh -o BatchMode=yes -o ConnectTimeout=15`** so a dead connection ends the job.
- **Never leave the session:** no `pwsh -File` or `run_in_background` through the
  built-in tools (they are denied anyway).
- **No Save-Context or Import-Context while jobs run**; job handles do not
  survive it. A server restart loses them too: check the log and restart the job.
- One build at a time. Tell the user what is running.
