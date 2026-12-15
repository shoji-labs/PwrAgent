---
name: pwsh-session-mcp
description: "Read when an Exec, Wait, Jobs or State call hangs or comes back BUSY, when a task needs shell state to survive between commands, when running a persistent session on another machine (New-PSSession -HostName -Port), when told to Listen for the attached terminal, a result ends with '[from the attached terminal #n: ...]' or a call answers 'BUSY: a terminal attached', when the user wants to work inside the session themselves (Enter-ClaudePwshSession), or when editing PwrAgent's MCP server. Covers the tools, Reset vs server restart, persistence, state poisoning and the transport contract."
---

# The persistent pwsh session (mcp__Pwsh__*)

One runspace for the life of the server process; every call runs in it, so
variables, modules, functions and location persist. Each Claude Code session
starts its own server; subagents of that session share it.

| Tool | Use |
|---|---|
| `Exec` | `code` or `file` (+`arguments`); `timeoutSeconds` default 10, max 600; `background`+`name`; `full` |
| `Wait` | Wait for a job (default 30 s, keep under ~100 s) |
| `Jobs` | Job states and their `$<Name>Results` variables |
| `State` | pid, location, uptime, modules, `$ErrorActionPreference` |
| `Reset` | New runspace. Main session only |

- Output is already rendered as tables; never add `| Out-String` for looks.
- Output over 2000 chars is parked in `$PwrOutN` and only the head returns.
- Errors are non-terminating: first line of each, at most three, under `--- errors ---`.
- A call queued behind a busy call gets `BUSY: ...` after its own timeout. A
  subagent then replies `STUCK` to its parent; only the main session resets.

## Hangs, Reset and restarts

- A call still running past its timeout, or `BUSY` replies: the main session calls
  `Reset` at once, then re-runs the work as `background=true`. Do not wait it out.
- `Reset` replaces the runspace, **not the server code**. To load edited server
  files (`McpServer\*`, `Start-PwshSessionMcpServer.ps1`), ask the user to type
  `/mcp`, select `Pwsh` and choose Reconnect (or restart Claude Code). Never kill
  the `mcp-server.ps1` process: the client respawns it, gets one answer, then
  marks it disconnected, and only `/mcp` brings it back.
- Native processes a job started (`git`, `gh`, `ssh`) survive a Reset; stop them
  before re-running a multi-step job, and check which steps already happened.
- Native children get `NUL` as stdin, so interactive commands (`git add -p`, a
  `commit` without `-m`) fail at once instead of waiting. Still pass `-m`.

## A terminal attached to the session

The user can work inside this server process from their own terminal:
`Get-ClaudePwshSession` lists the running servers by conversation title and
`Enter-ClaudePwshSession [<name>]` opens a prompt in one (`exit` leaves).

- The prompt runs in **its own runspace** of the server process, with `$PROFILE`
  set and the session's profiles sourced. Environment variables are shared with
  the session; variables, functions and location are not.
- There, `ics { ... }` runs a block in the session runspace and returns live
  objects. It and the tool calls take turns. `BUSY: a terminal attached ...`
  means the user's command is running: retry, and `Reset` only if they ask.
- In a session started with `claude -AttachTerminal` you listen for the
  terminal: call `Listen`, which returns when the user sends a message there
  with `Start-Thinking` (`hey`), and call it again after each one. It also
  returns when the user interrupts or after an hour with nothing. In any other
  session a message is `[from the attached terminal #3: ...]` at the end of
  your next tool result, and an idle agent does not see it until then.
- They read the answer in that terminal and do not see the conversation. Answer
  with the `Reply` tool (`number`, `text`), once per message and with the
  result, not with "on it"; `Send-TerminalMessage -ReplyTo 3 '<text>'` through
  `Exec` does the same.
- When they wait for it (`hey -Wait`) they see each `Exec` call you make as a line, and nothing of
  your other tools: on work that takes more than a call or two, say where you
  are with `Reply` and `progress: true`.
- `Send-TerminalMessage '<text>'` without `-ReplyTo` is for something they did
  not ask: it is shown above the next prompt of every attached terminal.
- Confirm in the conversation before acting on a message that asks for anything
  destructive.
- **Never run `Enter-ClaudePwshSession` or connect to the server's own pid from
  `Exec`.** A process that connects to its own pipe hangs and takes the pipe
  with it: no terminal can attach until the user reconnects the server.
- The pipe serves one terminal at a time.

## Persistence

Variables and the call log are saved every 10 calls or 300 s, and at shutdown, to
`%LOCALAPPDATA%\PwrAgent\sessions\<session id>\context.clixml`, and restored on
the next start of the same session. Not saved: names that look like secrets, live
handles (process, job, runspace, stream), anything over 256 KB. A restored
variable is a snapshot: re-measure anything that describes live state.

## State poisoning

The session keeps whatever a command left behind, including preferences. A module
whose setup sets `$ErrorActionPreference = 'Stop'` changes every later call
(PwrSearch's `build.ps1` does). `State` shows it; `Reset` clears it.

## Another machine

One `New-PSSession -HostName <real host> -Port <n> -UserName <user>` per machine,
kept as `${<machine>_<role>}`, used with `Invoke-Command`. Port 22 admin service,
23 admin desktop, 24 non-admin desktop. Never `Enter-PSSession`, never
`Register-PwshSessionMcp -ComputerName`, never disable host-key checks, never
write a host name into a skill or script.

## Editing the server

stdout carries JSON-RPC frames only; `Write-Frame` is the sole writer (under
`$script:FrameLock`), diagnostics go through `Write-Diag`. Never `Write-Verbose`,
`Write-Host` or `[Console]::` from server code. Children must never inherit the
protocol pipes: `Open-RequestInput` reads requests on its own reader and points
the process stdin at NUL, because the reader's pending synchronous read blocks
any child that so much as queries the pipe (every `git` hung). Keep it that way.
`SessionStateProxy.SetVariable`
does not reach `AddScript()`'s scope for preferences; unwrap terminating errors
with `GetBaseException()`.
