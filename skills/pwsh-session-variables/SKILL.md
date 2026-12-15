---
name: pwsh-session-variables
description: "Read before any Exec call that could return a lot (walks, logs, API responses, file content), when a prior result is needed again, or before handing data between agents. Park data in a named variable, return only the answer, reuse the variable."
---

# Park the data, return the answer

Only what a call returns costs tokens; a variable costs nothing until asked for.
Walking 873 files: 12,776 tokens returned raw, 22 tokens as `${files}.Count` plus
a 3-item summary.

- **One call per question:** fetch, park and print the answer together:
  `${files} = Get-ChildItem C:\repo -Recurse -File; ${files} | Group-Object Extension | Select-Object -First 5 Name, Count`
- **Small results:** just print them. Parking is for data you will query again.
- **Reuse, never re-run:** a later step uses `${files}`, not the command again.
  Re-run only when the data is stale (files written since) or gone (Reset).
- **Braces always:** `${name}`, never `$name`. `$name:` and `"$name.x"` parse wrong.
- **Good names:** `${buildFailures}`, not `${x}`. Names are restored by name after
  a restart and are how a later call finds work already done.
- **Scratch in a child scope:** `& { ... }`, so it does not clutter every save.
  Every bare assignment in this host is a global.

## Make the answer small

- Project: `Select-Object Name, Length`, `.Count`, `-First 20`.
- Aggregate in the session: `Measure-Object`, `Group-Object`, `Compare-Object`.
- Grep in the session: `${log} | Select-String 'pattern' -Context 0,3`.
- A diff, not both sides: `Compare-Object ${a} ${b}`.
- Failures as messages: `try { } catch { $_.Exception.Message }` in loops.
- Assign before formatting: `Format-Table` emits layout objects, not data.
- Park projections, not object graphs: one `FileInfo` serializes to ~900 KB.

## The call log

`$global:PwrAgentContext` holds the last 500 calls with their live output objects:
`$global:PwrAgentContext[-1].Output` is the previous result. Use it when you did
not name something; name anything you mean to come back to.

## Shared with subagents

Every agent in a session sends `Exec` to the same runspace. Hand over the
variable name, count and shape, never rows:
`${buildFailures} - 37 strings, 'file(line,col): error CSxxxx: message'`.
Namespace names per agent, check a handed-over name exists
(`Test-Path variable:buildFailures`), use absolute paths (one shared location),
and remember calls run one at a time. See **pwsh-subagent-handoff**.
