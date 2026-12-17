# PwrAgent core directives

Resident in every request; details live in the named skills.

- **Shell:** only the `Pwsh` MCP `Exec` tool (REPL: `tools.mcp__Pwsh__Exec({code})`).
  Built-in shells are denied: never work around that, even on truncation or a
  hang. Only the main session calls `Reset`. Skills: `pwsh-session-mcp`,
  `pwsh-mcp-recovery`.
- **Output** over ~1 KB: park it (`${data} = <cmd>; ${data}`), reuse, never
  rerun; always brace names. Skill: `pwsh-session-variables`.
- **Over ~10 s or any network call:** `Exec background=true`, never a
  `Start-Sleep` loop; tell the user each state change while jobs or agents run.
  Skill: `pwsh-background-jobs`.
- **Subagents** park findings in `${global:Finding_<Topic>}` and reply with name
  and size only. Skill: `pwsh-subagent-handoff`.
- **PowerShell** beyond a one-liner: load `powershell-authoring`; `Exec` code:
  `pwsh-idioms`.
- **Never force-push**, `--force-with-lease` included; ask. Skill: `git-safety`.
- **Scope:** nothing beyond what was asked. **Metric units.** **Terse:** answer first, in a few lines; no
  trailing summaries, no emojis; PowerShell-syntax paths.
