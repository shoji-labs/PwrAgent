---
name: pwragent-internals
description: "Read when working on the PwrAgent module, when asked how Claude Code gets its directives, memory location, skills or shell setting here, or when running a session on a local model with -Local."
---

# PwrAgent internals

PwrAgent wraps the `claude` executable: it assembles a system prompt, links
skills, redirects memory, forces the PowerShell tool on, and then execs Claude
Code. `Invoke-Claude.ps1` is the entry point, aliased to `claude`.

## `CLAUDE_USER_MD` - personal directives

Points at a personal directives file or its directory. Its `skills/` is linked
and its `settings.json` shared; its `CLAUDE.md` is **not** injected. The value
is **evaluated as a PowerShell expression**, so variables work:

```powershell
$env:CLAUDE_USER_MD = '${env:OneDrive}\Documents\PowerShell\CLAUDE.md'
```

If unset, a one-time startup tip offers to configure it with a
`[Y/n/never/e(xit)]` prompt; `never` writes `~/.claude/suppress_user_md_hint`.

## `CLAUDE_MEMORY_DIR` - memory redirection

Claude Code stores per-project memory and session state under
`~/.claude/projects`. When `CLAUDE_MEMORY_DIR` is set, PwrAgent migrates the
existing content there and replaces the original with a junction (Windows) or
symlink (Linux/macOS). Same expression evaluation as above.

Set this in a **local, non-synced profile snippet** on each machine. Personal and
work machines must point at different stores, so work memories never land in
personal sync and vice versa - the environment variable, not a shared directive,
decides the path.

If migration fails because the target already holds conflicting files, re-run
with `claude -ForceMemoryRedirect` to overwrite. An existing junction pointing
somewhere else is reported and left alone rather than silently repointed.

## Directives - only `CLAUDE-core.md` files are injected

`--append-system-prompt` carries PwrAgent's `CLAUDE-core.md`, then the
`CLAUDE-core.md` at the root of each `PSModulePath` **parent** repo, and nothing
else. `Get-ClaudeCoreDirective` lists them; the SubagentStart hook hands the
same set to subagents. The per-repo file is what gives a tree other than
PwrAgent's an always-on slot: the work tree cannot put a rule in PwrAgent's
file, which is personal and public. Module, repo
and personal `CLAUDE.md` files are not injected: a directive that is not needed
on nearly every request belongs in a skill. A `CLAUDE.md` still loads the native
Claude Code way when a session runs inside its tree.

Do not reintroduce a PSModulePath `CLAUDE.md` scan, and do not widen the core
lookup to module directories. The earlier one appended
`@<path>` lines that Claude Code does not resolve inside an appended system
prompt, so they cost tokens and delivered nothing; resolved, VTree's file
alone would have been about 72k tokens in every session.

A module's base directory can be read directly to understand it:

```powershell
$mod = Get-Module SomeModule
Get-ChildItem $mod.ModuleBase -Filter *.ps1 | Select-Object -ExpandProperty Name
```

## Skills discovery - `Sync-ClaudeSkills`

Claude Code discovers personal skills at `~/.claude/skills/<name>/SKILL.md`.
That directory is local and per-machine, so the skills themselves live in the
repos that own them and `Sync-ClaudeSkills` creates one junction per skill.
`Invoke-Claude` calls it every launch; it is idempotent, so it also self-heals a
new machine, a cleared `~/.claude`, or a newly added skill.

Scanned, with duplicates removed by resolved path:

1. each module directory on `PSModulePath`, for `skills/*/SKILL.md`
2. each `PSModulePath` **parent** repo, for `skills/*/SKILL.md` - this is what
   finds `PowerShell\skills` and `PSModules\skills` without hardcoding either,
   and what makes a differently-located repo on another machine work unchanged
3. the `CLAUDE_USER_MD` tree
4. `$env:CLAUDE_SKILL_DIRS`, a path-separator delimited escape hatch for a
   skills tree that is not beside a `Modules` directory

Safety rules: `~/.claude/skills/synced` is Anthropic-managed and never touched; a
real (non-link) directory at a target name is reported and left alone; a link
pointing elsewhere needs `-Force` to repoint; duplicate skill **names** across
owners are reported and the first wins, so names must be globally unique.

## Startup profiles - `-ClaudeProfile` / `-P`

One JSON file per named launch configuration, found in a `claude-profiles`
directory beside a `Modules` directory - the same PSModulePath-parent rule skills
use, so nothing is hardcoded and another machine's own set is picked up
unchanged. `CLAUDE_PROFILE_DIRS` is the escape hatch. `-ListProfiles` prints
them and `-ClaudeProfile` Tab-completes from a completer registered in the
module, which is what makes selecting one quick rather than something to look up.

Fields, all optional: `description`, `local`, `model`, `contextTokens`, `env`
(a map applied to the process) and `args` (extra claude arguments).

Precedence rules that matter:

- A profile supplies **defaults**; anything bound on the command line wins.
- Naming a different `-LocalModel` **discards** the profile's `contextTokens`
  and lets detection run, because one model's window applied to another
  over-declares it, and an over-declared window truncates silently.
- Profile `args` go before the caller's, so the caller's come later and win.
- When two directories define the same profile name, the first on
  `PSModulePath` wins, so a personal set can shadow a shared one by name.

Not `$profile` for a local variable anywhere near this code: that is the
automatic variable holding the pwsh profile path.

## Testing harness changes - pick the driver model for speed

Hooks, MCP registration, tool naming, settings and launch behaviour are
model-independent: any model that makes one tool call exercises them. Drive
those tests with the fastest reliable model and reserve `-P local` for testing
the local model itself.

Using the local model as a test driver costs about a minute of inference per
cycle and buys nothing, and a small model adds its own failure modes to the
measurement - printing a tool call as text instead of invoking it, so the thing
under test never runs at all. Both have happened here.

## `-Local` - running on a local model

`claude -Local` points Claude Code at ollama's Anthropic-compatible
`/v1/messages` instead of the API; no adapter is involved, and tool calling and
MCP work unchanged. `Enable-ClaudeLocalModel` composes the endpoint from
`-Scheme`, `-HostName` and `-Port` (a profile's `scheme`, `host` and `port`)
and resolves the model from `-LocalModel`, else the only installed one, else an
error listing them. It then sets `ANTHROPIC_BASE_URL`, `ANTHROPIC_AUTH_TOKEN`,
`ANTHROPIC_MODEL` and `ANTHROPIC_DEFAULT_HAIKU_MODEL`, and throws rather than
falling back: asking for a local session and silently getting a billed API one is
worse than an error.

The parameter is `-HostName`, never `-Host`: `$Host` is the automatic variable
for the host UI. The URL is built as `"${Scheme}://${HostName}:${Port}"` - the
braces are required, see **powershell-authoring**.

Nothing is read from `OLLAMA_*` environment variables. They configure the machine
running the server, so on a client they describe nothing whenever ollama runs in
a container, a VM or on another host - which is the normal case here. Server-side
settings such as `OLLAMA_KV_CACHE_TYPE`, `OLLAMA_FLASH_ATTENTION` and
`OLLAMA_KEEP_ALIVE` therefore belong on the container, and cannot be changed
without recreating it.

When a local endpoint does not answer, `Start-OllamaContainer` starts it:
`Get-ContainerRuntime` picks `wslc` on Windows (including
`$env:ProgramFiles\WSL\wslc.exe`, which is not always on PATH) and `docker`,
else `podman`, elsewhere. They share the same verbs. It then polls `/api/tags`
until the API answers, because a started container is not yet a ready server.
A remote endpoint is never started - it can only be started on its own host.

Two limits make or break this, both verified against the shipped Claude Code
binary:

- **`CLAUDE_CODE_MAX_CONTEXT_TOKENS`** is the only usable way to declare a custom
  model's window. Left unset, Claude Code says it "doesn't recognize the model"
  and **assumes 200k**, so it will not compact in time; ollama then discards
  whatever exceeds its real `num_ctx` without an error, which presents as an
  agent that quietly forgets the start of the conversation. Measured on this
  machine: assumed 200k against a real 32,768. Setting it also suppresses the
  unrecognized-model notice, which is a convenient confirmation that it took.
  `CLAUDE_CODE_AUTO_COMPACT_WINDOW` cannot do this job - its parser accepts only
  `auto` or 100k-1M.
- **`MAX_MCP_OUTPUT_TOKENS`** defaults to **25,000** tokens for a single MCP
  result, which is most of a small window in one careless call. `-Local` caps it
  at an eighth of the window unless the caller set a value.

The window is resolved from the server: `/api/ps` for a loaded instance's real
`num_ctx`, then `/api/show` for a `num_ctx` declared on the model, else a
conservative assumption with a warning. `-Verbose` names the source, because a
wrong number here is silent data loss rather than a visible failure.

Never take the window from `/api/show`'s `model_info.<arch>.context_length`.
That is the architecture's trained maximum - 262144 for qwen3moe - not what the
server will allocate, so declaring it over-states the window several times over.

Raising the real window means a model with a larger `num_ctx` (an `ollama create`
from a base model with `PARAMETER num_ctx`) and costs VRAM for KV cache: about
3 GB per 32k at f16 on a 30B model, halved by a `q8_0` cache, which measured
about 6% of decode speed to enable.

`ANTHROPIC_API_KEY` is cleared for the child process, since it would otherwise
take precedence over the local auth token. Claude Code warns that claude.ai
connectors are disabled whenever a token is set this way; that is expected.

Two more notices to expect in a local session, both harmless:

- "this session isn't eligible" for the new auto-mode classifier billing,
  because requests go through the local gateway rather than the API. Nothing
  breaks. The substantive point is not billing: with a local base URL the
  **auto-mode classifier runs on the local model too**, so a 30B model is making
  the permission decisions and each tool call waits on an extra local inference -
  seconds of apparent hang while the model is cold. Prefer explicit
  `--allowedTools` for local runs over relying on that classifier's judgement.
- A bare assignment such as `$x = Get-ChildItem` answers `(no output)`. That is
  correct and deliberate - the value went into `$x`. Ask `$x.Count` next, never
  `; $x`. See **pwsh-session-variables**.

## Other behaviour

- `CLAUDE_CODE_USE_POWERSHELL_TOOL=1` is set unconditionally.
- There is **no** `PWRAGENT_PROFILE`. It was removed as a dead end: the
  built-in PowerShell tool spawns a fresh process per call, so sourcing a
  profile there buys nothing that survives, and the hooks built on it never
  fired - the `PreToolUse` matcher said `Bash` while the tool is named
  `PowerShell`. Do not reintroduce it; a session that needs real shell state
  uses the `pwsh-session-mcp` server, which sources the whole `$PROFILE` chain.
- `Set-ClaudeConfig` ensures `defaultShell` is powershell in
  `~/.claude/settings.json`.
- `Invoke-Claude` takes a prompt from the **pipeline** (`'text' | claude -P local
  --print`) through a `ValueFromPipeline` parameter that collects in `process{}`
  while the launch happens in `end{}` - the launch must never sit in `process{}`,
  which runs once per input object and would start claude once per piped line.
  The collected text is then passed as claude's **prompt argument**, not on its
  stdin: claude is usually reached through an npm `.ps1` shim that re-pipes via
  `$input`, and measured from here the text arrives empty, after which claude
  runs with no prompt at all and answers from whatever context it has, with no
  error to explain it. The prompt goes first in the argument list so a variadic
  option cannot swallow it.
- When scripting `claude --print`, put the **prompt immediately after
  `--print`**. `--allowedTools` is variadic and swallows every following bare
  word, so a prompt placed after it becomes another tool name and the run dies
  with "Input must be provided either through stdin or as a prompt argument".
  A `--flag` terminates the list; a quoted sentence does not.
- A native install under `~/.local/bin` is preferred on `PATH`.
