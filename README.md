# PwrAgent

PowerShell-optimized launcher for [Claude Code](https://claude.ai/code).

**Documentation:** [shoji-labs.github.io/docs/pwragent](https://shoji-labs.github.io/docs/pwragent/). `Get-Help <command> -Online` opens a command's page.

PwrAgent makes Claude Code feel native to PowerShell users: it enables the PowerShell tool automatically, keeps a persistent `pwsh` session available as an MCP server, and links the skills every installed PowerShell module ships, so Claude knows your commands, conventions, and gotchas while paying only for the ones a task needs.


## Agents

The alias picks the agent. Each launch registers the `Pwsh` MCP server in that agent's own config,
takes its built-in shell away, links the skills where it reads them, and writes `AGENT-core.md`
into its user-level instructions file.

| Alias | Agent | Shell denied by | Skills read from | Instructions |
|---|---|---|---|---|
| `claude` | Claude Code | `Deny-BuiltinShell` hook | `~/.claude/skills` | `--append-system-prompt` |
| `codex` | Codex CLI | `--disable shell_tool --disable unified_exec` | `~/.agents/skills` | `~/.codex/AGENTS.md` |
| `copilot` | GitHub Copilot CLI | `--deny-tool shell` | `~/.agents/skills` | `~/.copilot/copilot-instructions.md` |
| `agy` | Antigravity CLI | `command(*)` deny rule | `~/.agents/skills` | `~/.gemini/GEMINI.md` |
| `grok` | Grok Build | `--disallowed-tools Bash` | `~/.agents/skills` | `~/.grok/AGENTS.md` |
| `qwen` | Qwen Code | `--exclude-tools run_shell_command` | `~/.qwen/skills` | `~/.qwen/QWEN.md` |
| `opencode` | opencode | `permission.bash = deny` | `~/.agents/skills` | `~/.config/opencode/AGENTS.md` |

- `Get-Agent` lists them and where each is installed; `Install-Agent` installs the missing ones
  with each vendor's installer, and `Install-Agent -Companions` adds Happier and tmux.
- `-Happier` (or `"happier": true` in a profile) hosts the agent in [Happier](https://github.com/happier-dev),
  so the session can be continued from a phone: `claude -Happier`, `codex -Happier`, `opencode -Happier`.
- Profiles live in an `agent-profiles` (or the older `claude-profiles`) directory beside any
  `Modules` directory on `PSModulePath`. A profile's `"agent"` field names the agent it is for;
  without one it is a Claude Code profile. `codex -P <name>` applies one; `-ListProfiles` lists them.
- `-AttachTerminal` opens the attached terminal as a tmux window when the shell runs inside tmux.
- `claude -Tmux` starts Claude Code in a new tmux session (wmux on Windows) and attaches to it, so
  the session survives the terminal closing and its panes can be split. Inside tmux it launches in place.

## Installation

```powershell
Install-Module PwrAgent -Scope CurrentUser
```

## Quick Start

```powershell
# Launch Claude Code
claude
```

`claude` (alias for `Invoke-Claude`) configures the session and hands off to the official CLI.

## What PwrAgent Does

On every invocation, `Invoke-Claude`:

- **Enables the PowerShell tool.** Sets `CLAUDE_CODE_USE_POWERSHELL_TOOL=1` so Claude uses `pwsh` instead of bash — with native cmdlet names, here-strings, and `$env:` syntax.
- **Injects only the core directives.** PwrAgent's slim `AGENT-core.md`, plus a `AGENT-core.md` at the root of each directives repo, is the only directive text appended to every request. See [Directives are skills](#directives-are-skills).
- **Links skills.** Finds every `skills/<name>/SKILL.md` owned by a module, a repo or your personal directives tree and links it into `~/.claude/skills`, so Claude Code loads it on demand. See [Skills](#skills).
- **Redirects Claude's memory store (optional).** When `$env:CLAUDE_MEMORY_DIR` is set, `~/.claude/projects` is migrated to that path and replaced with a junction/symlink. Useful for keeping work and personal memory stores separate on the same machine.
- **Checks for updates.** Warns if the module is behind the feed.

## Directives are skills

Injected directives sit in every request whether they are relevant or not, and the cost grows with every module on `$env:PSModulePath`. So PwrAgent does **not** inject module, repo or personal `CLAUDE.md` files. A module teaches Claude through skills instead. A `CLAUDE.md` still works the normal Claude Code way: it is loaded when you run Claude inside that module's tree.

The exception is a rule needed on nearly every request. PwrAgent's own live in its `AGENT-core.md`. A directives repo adds its own by putting a `AGENT-core.md` at its root, beside its `Modules` directory: every `$env:PSModulePath` parent is checked for one, the same way skills and profiles are found. That lets a work tree and a personal tree each carry always-on rules without sharing a file. Keep it short, because every line is paid for in every request and by every subagent.

## Skills

Claude Code keeps only each skill's name and `description:` resident and loads the body when it is needed. PwrAgent lets any module or repo ship skills and wires them up on every launch.

```
MyModule/
  MyModule.psd1
  skills/
    mymodule-usage/
      SKILL.md    # ← linked into ~/.claude/skills/mymodule-usage
```

`Sync-ClaudeSkills` (called by `Invoke-Claude`) looks for `skills/*/SKILL.md` in, in order:

1. every module directory on `$env:PSModulePath` — `<Modules>/<Name>/skills`
2. the repo that owns each `$env:PSModulePath` entry — `<repo>/skills`, beside `<repo>/Modules`
3. every directory listed in `$env:CLAUDE_SKILL_DIRS`
4. the personal directives tree — `skills/` beside `$env:CLAUDE_USER_MD`

Each skill gets a **junction** (Windows) or **symbolic link** (Linux/macOS) at `~/.claude/skills/<name>` pointing back at its source. The skills stay in the git repos that own them, so a `git pull` updates every skill in place and a new machine needs nothing copied by hand — clone, run `claude`, and the links are created.

The sync is idempotent and self-healing:

- A link that already points at the right source is left alone.
- A link whose target no longer exists is repointed silently.
- A link pointing at a different, existing source is reported; `Sync-ClaudeSkills -Force` repoints it.
- A real (non-link) directory at a target name is never touched, so a hand-written skill is not clobbered.
- When two owners ship the same skill name, the first wins and a warning names both.
- `synced` is reserved for Claude Code's managed skills and is never linked.

A tree reachable by more than one route (for example both a `PSModulePath` parent and the `CLAUDE_USER_MD` tree) is scanned once.

```powershell
Sync-ClaudeSkills -WhatIf     # show what would be linked
Sync-ClaudeSkills -Verbose    # link and explain every decision
```

## Exported Commands

| Command | Description |
|---------|-------------|
| `claude` / `Invoke-Claude` | Launch Claude Code (main entry point) |
| `Sync-ClaudeSkills` | Link module, repo and personal skills into `~/.claude/skills` |
| `Invoke-JsFunction` | Call a function the JavaScript REPL exposed through JsPwshBridge and wait for its result |

### Flags

| Flag | Description |
|------|-------------|
| `-Login` | Force re-login |
| `-ForceMemoryRedirect` | Overwrite target memory store on migration conflicts |
| `-ClaudeProfile <name>` / `-P` | Start from a named startup profile; Tab-completes |
| `-ListProfiles` | Show the available startup profiles |
| `-Executable <path>` | Launch this `claude` executable instead of the auto-detected one |
| `-Local` | Run the session on a local [ollama](https://ollama.com) model instead of the API |
| `-LocalModel <tag>` | Which local model to use; defaults to the only installed one |
| `-LocalContextTokens <n>` | Override the detected context window |
| `-LocalScheme` / `-LocalHost` / `-LocalPort` | Where ollama runs; defaults to `http`, `localhost`, `11434` |
| `-LocalContainer <name>` | Container to start if the endpoint is local and down |

## Startup profiles

```powershell
claude -ListProfiles          # what is available
claude -P local               # start from one; Tab completes the name
```

A profile is one JSON file holding the settings you would otherwise retype, so a session is selected by name instead of by flags. Put them in a `claude-profiles` directory beside a `Modules` directory — the same discovery rule as skills, so nothing is hardcoded and a second machine with its own set works unchanged. `CLAUDE_PROFILE_DIRS` is the escape hatch for a directory that lives elsewhere.

```json
{
  "description": "local GPU, 128k window",
  "local": true,
  "scheme": "http",
  "host": "localhost",
  "port": 11434,
  "container": "ollama",
  "model": "qwen3-coder-q5-128k:latest",
  "contextTokens": 131072,
  "env": { "MAX_MCP_OUTPUT_TOKENS": "8192" },
  "args": ["--max-turns", "40"]
}
```

Scheme, host and port are separate fields, so pointing a profile at a GPU box elsewhere on the LAN is a one-line edit rather than a flag you have to remember.

Every field is optional. A profile supplies **defaults**, so anything you type on the command line wins — and naming a different `-LocalModel` discards the profile's `contextTokens` rather than applying one model's window to another, because an over-declared window truncates silently instead of erroring. Profile `args` are placed before yours so yours take precedence.

## Running on a local GPU

```powershell
claude -Local
```

`-Local` points Claude Code at ollama's Anthropic-compatible endpoint, so the session runs on your own GPU and costs nothing. It verifies the server is reachable and the model installed, and **fails instead of falling back** — asking for a local session and silently getting a billed one is worse than an error.

It also declares the model's real context window through `CLAUDE_CODE_MAX_CONTEXT_TOKENS`. This matters more than it looks: Claude Code assumes **200k** for a model it does not recognize, and ollama discards whatever overflows its real `num_ctx` without reporting an error, so an undeclared window presents as an agent that quietly forgets the start of the conversation.

The window is resolved from the server itself, in this order, and `-Verbose` names the source it used:

1. `-LocalContextTokens`, or a profile's `contextTokens`
2. `/api/ps` — the `num_ctx` actually allocated to a loaded instance
3. `/api/show` — a `num_ctx` declared on the model
4. a conservative assumption, with a warning

Nothing is read from `OLLAMA_*` environment variables. Those configure the machine running the server, so on a client they describe nothing whenever ollama lives in a container, a VM or another host.

If the endpoint is on this machine and does not answer, `-Local` starts the container first — `wslc` on Windows, `docker` elsewhere — and waits for the API rather than assuming that a started container is a ready one. A server on another host is reported as such instead, since it can only be started there.

Because a small window is easy to fill, `-Local` also caps a single MCP result at an eighth of the window. Claude Code's default is 25,000 tokens, which is most of a 32k session in one careless call.

## Environment Variables

| Variable | Description |
|----------|-------------|
| `CLAUDE_USER_MD` | Personal directives tree: a directory or a `CLAUDE.md` file in it. Its `skills/` is linked and its `settings.json` shared. Evaluated as a PowerShell expression, so `'${env:USERPROFILE}\directives'` works |
| `CLAUDE_SKILL_DIRS` | Extra skills directories, separated like `PSModulePath`, each holding `<name>/SKILL.md` subdirectories. For a skills tree that is not beside a `Modules` directory. Each entry is evaluated as a PowerShell expression |
| `CLAUDE_PROFILE_DIRS` | Extra directories to search for startup profiles, separated like `PSModulePath` |
| `CLAUDE_MEMORY_DIR` | Target path for Claude's memory store (`~/.claude/projects` is redirected there) |
| `CLAUDE_EXECUTABLE` | Full path of the `claude` executable to launch when neither `-Executable` nor a profile's `executable` sets one |
| `CLAUDE_CONFIG_DIR` | Claude Code's config directory; when set, the Pwsh MCP server is registered in the `.claude.json` there instead of under the home directory |
| `CLAUDE_CODE_USE_POWERSHELL_TOOL` | Set to `1` automatically; tells Claude Code to use the PowerShell tool |
| `MAX_MCP_OUTPUT_TOKENS` | Cap on one MCP result; `-Local` sets it only if you have not |

## Dependencies

- **PwrBuild** — provides build tooling referenced by the bundled directives and skills.

## See Also

- [CHANGELOG](CHANGELOG.md)
- [Claude Code documentation](https://docs.anthropic.com/en/docs/claude-code)
