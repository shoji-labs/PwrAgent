---
name: pwsh-idioms
description: "Load before the first mcp__Pwsh__Exec call of a task. The short PowerShell idioms that keep code and output small: native tools called directly, the location set once, output parked as lines, text searched and parsed with Select-String (no ** glob), line ranges and counts, case rules, git as objects."
---

# Short idioms for the Pwsh session

Every call re-reads the whole conversation, and the code you send stays in it.
Measured on a coding task (Haiku 5.5, 2026-11-13): these rules cut the code sent
from 7.9K to 4.4K chars, to bash's level.

- **Native tools directly:** `npm test 2>&1`, `git log ...`, `node -e ...`.
  Never `cmd /c` (Windows only).
- **Location once:** the session keeps its location between calls. Set it in
  the first call if it is not already the project, then use relative paths;
  never repeat `Set-Location` or the path. Set it again only when the work
  moves to another repo, and once there, not in every call. A one-off command
  elsewhere takes the path instead (`git -C ..\other status`,
  `gh pr checks 68 -R owner/repo`).
- **No wrappers:** send the command bare. Not `& { ... } *>&1 | Out-String
  -Width 250` around every call, and not `Receive-Job` after `Wait`: the job's
  output is already in `${<Name>Results}`; print that, or slice it. Each
  wrapper is resent with every call and stays in the context.
- **Park output as lines:** `$log = npm test 2>&1`. No `Out-String`; it joins
  the lines into one string that every later call must re-split.
- **Search and parse with `Select-String`:**
  a summary: print the matching lines, `$log | Select-String '^\s+\d+ (passing|failing|pending)'`
  (it works whatever the counts; a line that is absent, such as "0 failing",
  is simply not printed, where `.Matches.Groups[1].Value` would throw);
  a block: `$log | Select-String 'should default' -Context 0,12`;
  a failure and its message in one call: in mocha's failure details the test
  title line ends with `:`, so
  `$log | Select-String '<topic>.*:$' -Context 0,6 | Select-Object -First 1`
  shows the title, the assertion and the test file line together; do not list
  every failure first or index by `LineNumber`;
  files: `Get-ChildItem test -Recurse -Filter *.js | Select-String 'x'`.
  `-SimpleMatch` takes the text literally, so never escape it
  (`-SimpleMatch '.redirect('`, not `'\.redirect\('`).
  There is no `**` glob: `-Path test/**/*.js` skips nested folders.
  Never `.IndexOf`, `[Array]::FindIndex` or `if (-match) { $Matches }` blocks.
- **Lines:** a range is `(Get-Content $f)[818..839]`; a count is
  `(Get-Content $f).Count` (`Measure-Object -Line` skips blank lines).
- **Case:** `-match`, `-eq` and `Select-String` ignore case; use `-cmatch`,
  `-ceq`, `-CaseSensitive` when it matters.
- **Git as objects:** `Get-GitLog -Count 3 -Path <file>` gives `Hash`, `Date`,
  `Author`, `Subject`; small raw `git` output is fine too. To search tracked
  code, `Find-GitContent '<text>' -SimpleMatch -Path 'test/*','examples/*'` (one
  row per match, recursive, no glob trap).
- **One call per question:** run, park and print the answer together; print a
  small answer directly; no call that only displays a variable.
