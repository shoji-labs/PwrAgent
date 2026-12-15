---
name: pwsh-mcp-economy
description: "Read before sending more than ~15 lines of code through mcp__Pwsh__Exec, before editing a file you have Read, or before writing non-ASCII text or running scripts over wsl/ssh. Long code goes in a .ps1 written with Write; helpers are session functions; Read files are edited with Edit."
---

# Spend fewer tokens on the code you send

The code sent to `Exec` stays in context for every later turn; in one session it
was ~47% of all shell traffic.

- **Over ~15 lines, run twice, or run over wsl/ssh/docker:** write a `.ps1` with
  the Write tool (in a scratch folder outside the repo) and run it in one line.
  Re-runs then cost one line. Never pipe a script to `pwsh -Command -`.
- **Repeated blocks become session functions** the first time:
  `function global:Get-Fingerprint([string]$Root) { ... }`, then call by name.
- **A file you Read is changed with Edit.** Rewriting it through `Exec` makes the
  harness send the whole file back as a "changed on disk" notice. Mechanical
  edits across many unread files can go through `Exec`; verify with a count.
- **Non-ASCII goes through Write or Edit.** `Exec` mis-encodes it (an em dash
  became `ΓÇö`); in `Exec` use `[char]0x2014`.
- **Quiet output:** `git add`/`commit` with `2>&1 | Out-Null`, then
  `git log -1 --format=%h`; no `-Verbose` on output you return; build logs read
  through their error summary, not their tail.
- Idioms for the code itself: **pwsh-idioms**.
