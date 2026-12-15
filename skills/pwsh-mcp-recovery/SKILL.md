---
name: pwsh-mcp-recovery
description: "Read when an mcp__Pwsh__Exec call fails, hangs, times out, returns BUSY or 'sent no response', when the Pwsh tools disappear, or when a job footer shows 'Cannot bind argument to parameter Job'. Symptom-to-fix table; the built-in shell is never the fallback."
---

# Recovering the session without leaving it

A failed call is not a reason to change tools: Bash and the built-in PowerShell
tool are denied. Match the symptom, apply the fix, retry through `Exec`.

| Symptom | Fix |
|---|---|
| `BUSY: call N has run Xs` | Subagent: reply `STUCK: <text>` and stop. Main session: `Reset`, then re-run the long call as `background=true`. |
| `TIMEOUT Ns: stopped` | Work longer than 10 s goes to `background=true`. Read the partial output first. |
| `sent no response` / call moved to background | Main session: `Reset` at once; do not wait or retry. |
| Pwsh tools gone (server disconnected) | Tell the user: run `/mcp`, select `Pwsh`, reconnect. Nothing else can restart it. |
| Edited server code has no effect | `Reset` does not reload code. Ask the user: `/mcp`, select `Pwsh`, Reconnect. Never kill `mcp-server.ps1`. |
| `git commit` hangs | Signing (`ac-sign`) waits on the Mac's Touch ID: ask the user to approve it. Run commits as a job. |
| `Cannot bind argument to parameter 'Job'` | The job table was saved and restored; re-run the job. |
| `Cannot index into a null array` / `null-valued expression` | The variable was never assigned: check `${x}.Count` first. |
| `Substring ... Index and length` | `$s.Substring(0, [math]::Min(N, $s.Length))`. |
| `keys with different casing` | `ConvertFrom-Json -AsHashtable`. |
| `SSH transport ... terminated` | Re-create the `New-PSSession`, then re-run. |
| Denied by the auto-mode classifier | Do not retry in another tool; explain or narrow the command. |
