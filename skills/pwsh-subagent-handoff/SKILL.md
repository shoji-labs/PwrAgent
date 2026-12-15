---
name: pwsh-subagent-handoff
description: "Read when splitting work across subagents or collecting their results. Each agent parks its finding in ${global:Finding_<Topic>} in the shared Pwsh session and replies with the name and size only; a stuck session is the parent's to reset."
---

# Subagents hand off through the shared session

A subagent costs ~22,000 tokens before it does anything: launch one only for work
that is long, parallel, or would flood the parent's context. A one-command task is
cheaper in the main session. Simple agents (one command, a test, a lookup) run
with `model: haiku`.

1. Give each agent a unique name in its prompt: `${global:Finding_<Topic>}`.
2. The agent computes and assigns in one `Exec`:
   `${global:Finding_<Topic>} = <work>; ${global:Finding_<Topic>}`.
3. It replies with exactly `Finding_<Topic> = <value>` or `<name> - <count> <shape>`,
   never rows.
4. The parent reads them in one call:
   `'Finding_A','Finding_B' | % { "$_ = $(Get-Variable $_ -Scope Global -ValueOnly -EA Ignore)" }`.
   Trust the variable, not the reply text.

- Park data, not live handles. Never write a name that is not yours.
- Session unreachable: the agent says so; it never switches shell tools.

## Stuck session

A subagent whose call returns `BUSY`, times out or gets no response replies
`STUCK: <error text>` plus the `Finding_*` names it already wrote, and stops. It
never calls `Reset`. The parent resets once, checks which findings survive,
and re-runs only the missing work.

## Keep the user informed

After launching, say how many agents run and what each does. Post each result as
it arrives with the count still running. Answer "how many?" from launched minus
notified. Never go silent while agents run.
