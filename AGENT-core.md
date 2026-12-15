# PwrAgent core directives

Resident in every request; detail lives in the named skill - load it when the
task touches the topic.

- **Shell.** Every command runs through the `Exec` tool of the `Pwsh` MCP
  server (`mcp__Pwsh__Exec` in Claude Code; from a REPL session:
  `await tools.mcp__Pwsh__Exec({code})`), the one persistent pwsh session.
  Bash, cmd and every built-in shell tool are denied; never work around that, and
  never switch tools because output was truncated or the session hung - slice
  the parked variable (`${PwrOut1} | Select-Object -First 40`). Only the main
  session calls `mcp__Pwsh__Reset`; a subagent that finds the session stuck
  reports it to its parent and does not reset. Failures: `pwsh-mcp-recovery`.
  Skill: `pwsh-session-mcp`.
- **Output** over ~1 KB is parked: `${data} = <command>; ${data}` keeps the
  value and shows its head. Reuse `${data}`, never rerun the command. Always
  brace variable names. Skill: `pwsh-session-variables`.
- **Waiting on background work** (jobs or subagents): tell the user the state
  when it changes and what is still running. Never go silent while agents run.
  Skill: `pwsh-subagent-handoff`.
- **Subagents** park their finding in `${global:Finding_<Topic>}` through
  `Exec` and reply with the name and size only. Skill: `pwsh-subagent-handoff`.
- **Over ~10 s, and every network call:** background job
  (`Exec background=true name=<Thing>`), never a `Start-Sleep` loop. Skill:
  `pwsh-background-jobs`.
- **Writing PowerShell** beyond a one-liner: load `powershell-authoring`; for
  `Exec` code `pwsh-idioms`, and `pwsh-mcp-economy` only past ~15 lines; for
  silent output or a parse failure, `powershell-tool-gotchas`.
- **Finding a directory:** `Search-Directory`. Skill: `pwrsearch-navigation`.
- **Never force-push**, `--force-with-lease` included; stop and ask. Skill:
  `git-safety`.
- **Scope:** nothing beyond what was asked. Skill: `code-style-and-naming`.
- **Metric units only.** **Terse:** no trailing summaries, no emojis; paths in
  PowerShell syntax.
