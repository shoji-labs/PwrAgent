[CmdletBinding(PositionalBinding=$false)]
param(
  [switch]$ForceMemoryRedirect,
  # Named startup profile from a claude-profiles directory. Explicit parameters
  # still win, so a profile supplies defaults rather than overriding intent.
  [Alias('P')]
  [string]$ClaudeProfile,
  [switch]$ListProfiles,
  # Full path to a claude executable to launch instead of the auto-detected one.
  # For testing a specific build (e.g. a vendor build of Claude Code installed under
  # Program Files) without touching PATH or the managed install locations.
  # When neither this nor a profile sets it, $env:CLAUDE_EXECUTABLE is used if
  # set; otherwise the executable is auto-detected as before.
  [string]$Executable,
  # Run on this machine's GPU through ollama instead of the API.
  [switch]$Local,
  [string]$LocalModel,
  [int]$LocalContextTokens,
  # Where ollama runs, as separate values so a profile can state each. Defaults
  # to this machine, where a stopped container is started automatically.
  [ValidateSet('http', 'https')]
  [string]$LocalScheme,
  [string]$LocalHost,
  [int]$LocalPort,
  [string]$LocalContainer,
  # Hand the arguments to claude exactly as given. Without it, a run that
  # carries a prompt is made pwsh-native: --print --output-format stream-json
  # --verbose are added and the NDJSON is parsed, so `claude 'count to 20'`
  # returns objects like any other cmdlet instead of a transcript. -Raw turns
  # both halves off and returns claude's own text.
  [switch]$Raw,
  # Also open a second console that enters this session's Pwsh MCP session
  # (Enter-ClaudePwshSession) as soon as claude has started it: a new tab of the
  # terminal this runs in where that can be told (tmux, Windows Terminal, iTerm),
  # else a new terminal window. Only for an interactive session.
  [switch]$AttachTerminal,
  # Host claude in Happier (happier claude ...), so the session can be continued
  # from the Happier app. A profile turns it on with "happier": true.
  [switch]$Happier,
  # Start claude inside a new tmux session (wmux on Windows) and attach to it, so
  # the session survives the terminal closing and can be split or reattached.
  # Ignored when the shell is already inside tmux. Only for an interactive session.
  [switch]$Tmux,
  # Piped text is forwarded to claude's own stdin, so
  # `Get-Content prompt.txt -Raw | claude --print` works. Without a
  # pipeline-bound parameter the binder rejects the pipeline outright, because
  # CmdletBinding makes this an advanced function and binding is then strict.
  [Parameter(ValueFromPipeline)]
  [string[]]$InputObject,
  [Parameter(ValueFromRemainingArguments)]
  [string[]]$ClaudeArgs = @()
)

begin {
  . (Join-Path $PSScriptRoot 'Get-ClaudeExecutable.ps1')
  . (Join-Path $PSScriptRoot 'Test-CorePowerShell.ps1')
  . (Join-Path $PSScriptRoot 'Test-ProfileSetup.ps1')
  . (Join-Path $PSScriptRoot 'Test-IsModuleUpToDate.ps1')
  . (Join-Path $PSScriptRoot 'Enable-ClaudeMemoryRedirect.ps1')
  . (Join-Path $PSScriptRoot 'Set-ClaudeConfig.ps1')
  . (Join-Path $PSScriptRoot 'Get-ClaudeSharedSettings.ps1')
  . (Join-Path $PSScriptRoot 'Sync-ClaudeSkills.ps1')
  . (Join-Path $PSScriptRoot 'Register-PwshSessionMcp.ps1')
  . (Join-Path $PSScriptRoot 'Enable-ClaudeLocalModel.ps1')
  . (Join-Path $PSScriptRoot 'Start-OllamaContainer.ps1')
  . (Join-Path $PSScriptRoot 'ClaudeProfiles.ps1')
  . (Join-Path $PSScriptRoot 'Start-AttachedTerminal.ps1')
. (Join-Path $PSScriptRoot 'Get-AgentCoreDirective.ps1')

  # Listing is a query, not a launch: answer it before any setup work runs.
  # 'return' here leaves begin{} only, so end{} checks the same flag.
  $script:listOnly = [bool]$ListProfiles
  if ($script:listOnly) { Show-ClaudeProfile -Agent claude; return }

  # -Tmux: hand the whole launch to a new tmux session and attach to it. The
  # pane runs this script again with the same parameters, so every setup step,
  # the environment delta and the working directory are computed there, inside
  # the session; tmux's server environment, not this shell's, is what a pane
  # inherits. 'return' leaves begin{} only, so end{} checks the same flag.
  $script:handedToTmux = $false
  if ($Tmux -and $env:TMUX) {
    Write-Verbose '-Tmux: already inside tmux; launching in this pane.'
  } elseif ($Tmux) {
    $tmuxPath = Get-Command tmux -CommandType Application -ErrorAction Ignore | Select-Object -First 1 -ExpandProperty Source
    if (-not $tmuxPath) { throw 'tmux is not installed (wmux provides tmux.exe on Windows). Run: Install-Agent -Companions' }
    if ($MyInvocation.ExpectingInput -or [Console]::IsOutputRedirected) {
      throw '-Tmux needs an interactive session at a console, with no piped input.'
    }
    $relaunchParameters = @{}
    foreach ($entry in $PSBoundParameters.GetEnumerator()) {
      if ($entry.Key -in 'Tmux', 'InputObject', 'ClaudeArgs') { continue }
      # A switch is stored as a bool: a deserialised SwitchParameter does not bind.
      $relaunchParameters[$entry.Key] = if ($entry.Value -is [switch]) { $entry.Value.IsPresent } else { $entry.Value }
    }
    $relaunchFile = Join-Path ([IO.Path]::GetTempPath()) "pwragent-tmux-$([guid]::NewGuid().ToString('n')).clixml"
    @{ Parameters = $relaunchParameters; ClaudeArgs = @($ClaudeArgs) } | Export-Clixml -LiteralPath $relaunchFile
    $relaunchScript = [IO.Path]::ChangeExtension($relaunchFile, '.ps1')
    # A Claude started from another Claude's shell inherits
    # CLAUDE_CODE_CHILD_SESSION and silently stops saving its transcript.
    Set-Content -LiteralPath $relaunchScript -Value @(
      "Remove-Item Env:CLAUDE_CODE_CHILD_SESSION -ErrorAction Ignore"
      "`$relaunch = Import-Clixml -LiteralPath '$relaunchFile'"
      "Remove-Item -LiteralPath '$relaunchFile', '$relaunchScript' -ErrorAction Ignore"
      "`$relaunchParameters = `$relaunch.Parameters"
      "`$relaunchArgs = @(`$relaunch.ClaudeArgs)"
      "& '$($MyInvocation.MyCommand.Path)' @relaunchParameters @relaunchArgs"
    )
    Write-Verbose "-Tmux: starting a tmux session that runs $relaunchScript"
    # -NoExit leaves the pane at a prompt when claude exits, like any shell pane.
    & $tmuxPath new-session -c $PWD.ProviderPath pwsh -NoLogo -NoExit -File $relaunchScript
    $script:handedToTmux = $true
    return
  }

  Test-CorePowerShell -ScriptPath $MyInvocation.MyCommand.Path `
      -BoundParameters $PSBoundParameters -RemainingArgs $ClaudeArgs `
      -Verbose:($VerbosePreference -eq 'Continue')

  Test-ProfileSetup

  # Every variable that the module or a profile wants to influence is written
  # into a child-only env delta - never into the parent shell. The child
  # inherits the full parent env from ProcessStartInfo, so a value the caller
  # had set stays at that value unless the delta explicitly overrides it.
  # Null in the delta means "remove this variable from the child env" (so a
  # profile can hide a parent ANTHROPIC_API_KEY from the local-mode child).
  $script:envDelta = [ordered]@{}
  # Enable PowerShell tool in all cases.
  $script:envDelta['CLAUDE_CODE_USE_POWERSHELL_TOOL'] = '1'

  # The prompt is taken out of the remaining arguments HERE, before a profile
  # prepends its own, and re-added first in end{}. Both halves are needed:
  # local.json contributes args: ['--allowedTools','mcp__Pwsh__Exec'], so after
  # the merge the first element is '--allowedTools' - a later check saw no
  # prompt, skipped --print, and `claude -P local 'count to 20'` opened an
  # interactive session - and a prompt left sitting behind that option is
  # swallowed by it, because --allowedTools is variadic.
  #
  # A bare first argument is the prompt. A flag-first call has none, which is
  # what keeps `claude --version` and friends passing straight through.
  #
  # Unless it is one of claude's subcommands: those are from the Commands
  # section of `claude --help`, plus remote-control and its alias rc, which
  # that help does not list. Measured, `claude rc` was sent as the prompt 'rc'
  # with --print added, and remote-control exited with 'Unknown argument:
  # --print'. A subcommand gets the caller's arguments and nothing else: the
  # subcommands accept neither --print nor --append-system-prompt, and only
  # some accept --settings.
  $claudeSubcommands = @(
      'agents', 'attach', 'auth', 'auto-mode', 'doctor', 'gateway', 'import', 'install', 'logs', 'mcp',
      'plugin', 'plugins', 'purge', 'respawn', 'rm', 'setup-token', 'stop', 'kill', 'ultrareview',
      'update', 'upgrade', 'remote-control', 'rc'
  )
  $script:callerPrompt = $null
  $script:callerSubcommand = $null
  if ($ClaudeArgs.Count -gt 0 -and -not ([string]$ClaudeArgs[0]).StartsWith('-')) {
      if ($claudeSubcommands -ccontains [string]$ClaudeArgs[0]) {
          $script:callerSubcommand = [string]$ClaudeArgs[0]
      } else {
          $script:callerPrompt = [string]$ClaudeArgs[0]
      }
      $ClaudeArgs = @($ClaudeArgs | Select-Object -Skip 1)
  }

  # A profile only fills in what the caller did not state, so an explicit
  # -LocalModel or -Local on the command line always wins over the file.
  if ($ClaudeProfile) {
    $prof = Resolve-ClaudeProfile -Name $ClaudeProfile
    $label = if ($prof.description) { "$($prof.Name) - $($prof.description)" } else { $prof.Name }
    Write-Verbose "PwrAgent profile: $label"
    if ($prof.local -and -not $PSBoundParameters.ContainsKey('Local')) { $Local = [switch]::Present }
    if ($prof.model -and -not $LocalModel) { $LocalModel = [string]$prof.model }
    # A window belongs to the model it was measured for. If the caller named a
    # different model, drop the profile's number and let it be detected:
    # over-declaring a window is silent truncation, not an error.
    if ($prof.contextTokens -and -not $LocalContextTokens -and -not $PSBoundParameters.ContainsKey('LocalModel')) {
      $LocalContextTokens = [int]$prof.contextTokens
    }
    if ($prof.scheme -and -not $LocalScheme) { $LocalScheme = [string]$prof.scheme }
    if ($prof.host -and -not $LocalHost) { $LocalHost = [string]$prof.host }
    if ($prof.port -and -not $LocalPort) { $LocalPort = [int]$prof.port }
    if ($prof.container -and -not $LocalContainer) { $LocalContainer = [string]$prof.container }
    if ($prof.executable -and -not $Executable) { $Executable = [string]$prof.executable }
    if ($prof.happier -and -not $PSBoundParameters.ContainsKey('Happier')) { $Happier = [switch]::Present }
    foreach ($entry in $prof.env.PSObject.Properties) {
      $script:envDelta[$entry.Name] = [string]$entry.Value
    }
    # Profile args first so anything the caller typed comes later and wins.
    if ($prof.args) { $ClaudeArgs = @($prof.args) + @($ClaudeArgs) }
  }

  # Optional override, only when set; unset leaves auto-detection unchanged.
  if (-not $Executable -and $env:CLAUDE_EXECUTABLE) { $Executable = $env:CLAUDE_EXECUTABLE }

  # Before anything expensive: a -Local run that cannot reach the model should
  # fail here, not after syncing skills and registering servers.
  if ($Local) {
    # Splatted so an unset -LocalBaseUrl does not overwrite the function's own
    # default with an empty string.
    $localModelArgs = @{
      Model         = $LocalModel
      ContextTokens = $LocalContextTokens
      Verbose       = ($VerbosePreference -eq 'Continue')
    }
    if ($LocalScheme) { $localModelArgs.Scheme = $LocalScheme }
    if ($LocalHost) { $localModelArgs.HostName = $LocalHost }
    if ($LocalPort) { $localModelArgs.Port = $LocalPort }
    if ($LocalContainer) { $localModelArgs.Container = $LocalContainer }
    $localDelta = Enable-ClaudeLocalModel @localModelArgs
    foreach ($key in $localDelta.Keys) { $script:envDelta[$key] = $localDelta[$key] }
  }

  # Use $script:onWindows (not $script:isWindows) to avoid colliding with the read-only automatic variable $IsWindows.
  $script:onWindows = $IsWindows -or $env:OS -eq 'Windows_NT'

  # Platform-appropriate home directory.
  $script:homeDir = [System.Environment]::GetFolderPath('UserProfile')

  # Redirect ~/.claude/projects to $env:CLAUDE_MEMORY_DIR if set (one-time tip if not).
  Enable-ClaudeMemoryRedirect -HomeDir $script:homeDir -Force:$ForceMemoryRedirect

  # Shared settings from the personal directives tree, passed with --settings.
  $script:sharedSettings = Get-ClaudeSharedSettings -Verbose:($VerbosePreference -eq 'Continue')

  # Ensure defaultShell is set to powershell in ~/.claude/settings.json, unless
  # the shared settings already carry it.
  Set-ClaudeConfig -HomeDir $script:homeDir -SharedSettingsPath $script:sharedSettings -Verbose:($VerbosePreference -eq 'Continue')

  # Link module-owned and personal skills into ~/.claude/skills. Idempotent, so
  # it also self-heals: a new machine, a cleared ~/.claude, or a newly added
  # skill is picked up on the next launch with nothing to install by hand.
  # Capture the summary object: unassigned it lands on the pipeline and prints a
  # table on every launch. -Quiet also silences the per-link lines unless asked.
  $script:verbose = $VerbosePreference -eq 'Continue'
  $skillSync = Sync-ClaudeSkills -HomeDir $script:homeDir -Quiet:(-not $script:verbose) -Verbose:$script:verbose
  Write-Verbose "Skills: $($skillSync.Linked) linked, $($skillSync.Current) current, $($skillSync.Skipped) skipped of $($skillSync.Total) under $($skillSync.Root)."

  # Keep the persistent-session MCP server registered so Claude starts it every
  # session. Cheap when already correct: a read of .claude.json and nothing else.
  # The file lives under CLAUDE_CONFIG_DIR when the child gets one. A vendor build
  # of Claude Code (a *-claude-code.exe launcher beside claude) sets it to
  # ~/.claude itself at launch, after this runs, so predict that.
  $configDir = if ($script:envDelta.Contains('CLAUDE_CONFIG_DIR')) { $script:envDelta['CLAUDE_CONFIG_DIR'] } else { $env:CLAUDE_CONFIG_DIR }
  if (-not $configDir -and $Executable -and (Test-Path -Path (Join-Path (Split-Path -Parent $Executable) '*-claude-code.exe'))) {
    $configDir = Join-Path $script:homeDir '.claude'
  }
  Register-PwshSessionMcp -HomeDir $script:homeDir -ConfigDir $configDir -Verbose:($VerbosePreference -eq 'Continue')
  # Every Pwsh tool runs without asking: the session is claude's only shell.
  . (Join-Path $PSScriptRoot 'AgentCatalog.ps1')
  . (Join-Path $PSScriptRoot 'AgentSetup.ps1')
  Set-AgentMcpApproval -Agent (Get-AgentDefinition -Name claude)

  # Prefer ~/.local/bin native install first
  $sep = [System.IO.Path]::PathSeparator
  $claudePath = Join-Path $HOME '.local' 'bin'
  if ((Test-Path $claudePath) -and ($env:PATH -notlike "*$claudePath*")) {
    $env:PATH = "$claudePath$sep$env:PATH"
  }

  $script:stdin = [System.Collections.Generic.List[string]]::new()
}

# Collect the pipeline here and launch in end{}. The launch must not live in
# process{}, which runs once per input object - piping a file line by line
# would otherwise start claude once per line.
process {
  foreach ($line in $InputObject) { $script:stdin.Add($line) }
}

end {
  if ($script:listOnly -or $script:handedToTmux) { return }

  # Welcome banner
  # Get-Module returns nothing when this script is launched by path rather than
  # through the imported module, which is what printed 'v?'. Fall back to the
  # manifest sitting beside it - and to Test-ModuleManifest rather than
  # Import-PowerShellDataFile, which refuses this manifest outright because
  # Author and Copyright interpolate $env: values. The adjacent manifest is also
  # the right answer over -ListAvailable, which could report a different
  # installed copy than the code actually running.
  $pwrAgentVersion = (Get-Module PwrAgent -ErrorAction SilentlyContinue)?.Version
  if (-not $pwrAgentVersion) {
    $manifestPath = Join-Path $PSScriptRoot 'PwrAgent.psd1'
    $pwrAgentVersion = (Test-ModuleManifest -Path $manifestPath -ErrorAction SilentlyContinue)?.Version
  }
  if (-not $pwrAgentVersion) { $pwrAgentVersion = '?' }
  Write-Host "Welcome to PwrAgent v$pwrAgentVersion" -ForegroundColor Cyan

  Test-IsModuleUpToDate

  # --- System prompt assembly ---
  # Helper: shorten paths under MyDocuments to ${MyDocuments}\...
  $script:myDocs = [Environment]::GetFolderPath('MyDocuments')
  function Format-DirectivePath([string]$p) {
      if ($p.StartsWith($script:myDocs, [System.StringComparison]::OrdinalIgnoreCase)) {
          '${MyDocuments}\' + $p.Substring($script:myDocs.Length).TrimStart('\')
      } else { $p }
  }

  # Only slim core directives are resident: PwrAgent's AGENT-core.md and the
  # AGENT-core.md of each directives tree (Get-AgentCoreDirective). Every
  # other directive lives in a skill (linked by Sync-ClaudeSkills), which costs
  # only its description until loaded. Module and personal CLAUDE.md files are
  # not injected: Claude Code already loads the CLAUDE.md of the repo it runs
  # in, and injecting every module's file into every session made the resident
  # cost grow with PSModulePath (VTree's alone is ~72k tokens).
  $systemPromptParts = [System.Collections.Generic.List[string]]::new()
  foreach ($coreMd in (Get-AgentCoreDirective)) {
      Write-Verbose "Injecting core directives: $(Format-DirectivePath $coreMd)"
      $systemPromptParts.Add((Get-Content -LiteralPath $coreMd -Raw))
  }

  if (-not $env:CLAUDE_USER_MD) {
      $suppressFile = Join-Path $script:homeDir '.claude' 'suppress_user_md_hint'
      if (-not (Test-Path $suppressFile)) {
          Write-Host ""
          Write-Host "Tip: set `$env:CLAUDE_USER_MD to your personal directives directory. Its skills/"
          Write-Host "     are linked into ~/.claude/skills and its settings.json is shared every session."
          Write-Host ""
          Write-Host "     The value is evaluated as a PowerShell expression, so you can use variables:"
          Write-Host "       `$env:CLAUDE_USER_MD = '`${env:USERPROFILE}\my-claude-directives'"
          Write-Host "       `$env:CLAUDE_USER_MD = '`${env:OneDrive}\Claude\directives'"
          Write-Host ""
          Write-Host "     Put each directive in skills/<name>/SKILL.md."
          Write-Host ""
          $answer = Read-Host "Show this tip next time? [Y/n/never/e(xit)]"
          if ($answer -match '^[nN]ever$') {
              New-Item -ItemType File -Path $suppressFile -Force | Out-Null
              Write-Host "Got it — tip suppressed permanently. Set CLAUDE_USER_MD any time to enable personal directives."
          } elseif ($answer -match '^[nN]$') {
              New-Item -ItemType File -Path $suppressFile -Force | Out-Null
              Write-Host "Got it — tip suppressed. Set CLAUDE_USER_MD any time to enable personal directives."
          } elseif ($answer -match '^([eE]|[eE]xit)$') {
              return
          }
          Write-Host ""
      }
  }

  $systemPromptArgs = if ($systemPromptParts.Count -gt 0) {
      Write-Verbose "System prompt assembled: $($systemPromptParts.Count) directive(s)"
      @('--append-system-prompt', ($systemPromptParts -join "`n`n"))
  } else { @() }
  # --- End system prompt assembly ---

  # PowerShell's binder matches a '--verbose' argument to this script's own
  # -Verbose common parameter, so the flag never reaches Claude Code - and
  # '--output-format stream-json' refuses to run without it. Forward it so a
  # flag the caller clearly meant for claude actually gets there.
  if ($PSBoundParameters.ContainsKey('Verbose') -and $ClaudeArgs -notcontains '--verbose') {
      Write-Verbose "Forwarding --verbose to claude (bound to this script's -Verbose by the parameter binder)."
      $ClaudeArgs = @($ClaudeArgs) + '--verbose'
  }

  $claudeExe = Get-ClaudeExecutable -Path $Executable
  if (-not $claudeExe) {
      Write-Error "Could not locate the 'claude' executable. Install Claude Code."
      return
  }
  $claudePath = if ($claudeExe -is [System.IO.FileInfo]) { $claudeExe.FullName } else { $claudeExe.Source }

  # Build the argument list. Piped text is handed over as claude's prompt
  # argument rather than on its stdin. Forwarding stdin looks tidier and does
  # not survive the trip: claude is usually reached through an npm .ps1 shim
  # that re-pipes via $input, and measured from here the text arrives empty -
  # claude then runs with no prompt at all and answers from whatever context
  # it has, with no error to say why. The prompt goes FIRST so that a variadic
  # option such as --allowedTools cannot swallow it; commander accepts the
  # positional in any position. One caveat: a prompt beyond the Windows
  # command-line limit (~32k chars) will not fit, so pipe a summary rather
  # than a whole corpus.
  $argList = [System.Collections.Generic.List[string]]::new()
  if ($script:callerSubcommand) {
      $argList.Add($script:callerSubcommand)
  }
  elseif ($script:callerPrompt -or $script:stdin.Count -gt 0) {
      # Both can be present - `Get-Content data.txt | claude 'summarise this'` -
      # and they are joined into one prompt rather than handed over as two
      # positionals, which commander rejects. Nothing the caller supplied is
      # dropped, and the whole thing still goes FIRST, ahead of the profile's
      # arguments: measured, a prompt left behind local.json's
      # '--allowedTools mcp__Pwsh__Exec' was swallowed by that variadic option
      # and claude exited with 'Input must be provided ... when using --print'.
      $promptParts = @()
      if ($script:callerPrompt)       { $promptParts += $script:callerPrompt }
      if ($script:stdin.Count -gt 0)  { $promptParts += ($script:stdin -join [System.Environment]::NewLine) }
      $argList.Add(($promptParts -join ([System.Environment]::NewLine * 2)))
  }
  foreach ($a in $ClaudeArgs) { $argList.Add([string]$a) }

  # A caller's own --settings wins over the shared one.
  if ($script:sharedSettings -and -not $script:callerSubcommand -and $ClaudeArgs -notcontains '--settings') {
      Write-Verbose "Shared settings: $script:sharedSettings"
      $argList.Add('--settings')
      $argList.Add($script:sharedSettings)
  }

  # Pwsh-native by default: a run carrying a prompt should behave like a cmdlet
  # and return objects, not a terminal transcript. So the flags that make claude
  # emit machine-readable events are added here, and the NDJSON is parsed on the
  # way out.
  #
  # The prompt is DETECTED, not bound to a positional parameter. Even with
  # PositionalBinding=$false, a Position=0 parameter captures the first argument
  # whatever it is - measured: `--model sonnet` bound '--model' as the prompt -
  # so `claude --version` and every other flag-first call would break. A bare
  # first argument from the caller is the prompt instead, which leaves those
  # calls alone; $script:callerPrompt is captured in begin{} because a profile's
  # own args are prepended before this point.
  #
  # Anything already stated wins: -Raw, an explicit --print or -p, or an
  # --output-format from the caller or the profile leaves the arguments as given.
  $script:hasPrompt = -not $script:callerSubcommand -and (($script:stdin.Count -gt 0) -or [bool]$script:callerPrompt)
  $script:callerChoseFormat = ($ClaudeArgs -contains '--print') -or ($ClaudeArgs -contains '-p') -or
      ($ClaudeArgs -contains '--output-format')
  $script:parseJson = $script:hasPrompt -and -not $Raw -and -not $script:callerChoseFormat
  if ($script:parseJson) {
      Write-Verbose 'Prompt run: adding --print --output-format stream-json and parsing the events. Pass -Raw to opt out.'
      $argList.Add('--print')
      $argList.Add('--output-format')
      $argList.Add('stream-json')
      # stream-json refuses to run without it, and -Verbose may already have
      # forwarded one.
      if ($argList -notcontains '--verbose') { $argList.Add('--verbose') }
  }

  # AFTER the flags above, never before. --append-system-prompt swallows what
  # follows it, so flags appended behind it never reach claude: measured, the
  # run printed its answer as plain text and came back as 20 parsed integers
  # instead of 3 stream-json events. Same trap as --allowedTools and the prompt.
  if (-not $script:callerSubcommand) {
      foreach ($a in $systemPromptArgs) { $argList.Add([string]$a) }
  }

  # Launch with ProcessStartInfo, not Start-Process. Start-Process -ArgumentList
  # space-JOINS the array without quoting, so every argument that contains a
  # space - the prompt, and the whole --append-system-prompt payload - is
  # re-split into separate tokens by the child: the prompt is shredded and the
  # system prompt collapses to its first word, which is why a piped or --print
  # prompt silently fails to reach the model. ProcessStartInfo.ArgumentList is a
  # collection whose members .NET quotes per-platform, so each argument crosses
  # intact on Windows, macOS and Linux alike - except through a .cmd shim, which
  # no quoting saves: cmd.exe ends the command line at the first newline.
  # Get-ClaudeExecutable resolves npm's shim to its exe; this is for a shim it
  # cannot resolve, so the loss is at least said.
  if ([IO.Path]::GetExtension($claudePath) -in '.cmd', '.bat' -and ($argList -match '[\r\n]')) {
      Write-Warning "claude is a batch shim (${claudePath}): cmd.exe cuts every multi-line argument at its first line, so the core directives and any multi-line prompt will not reach claude whole. Pass -Executable with the real claude.exe."
  }
  $psi = [System.Diagnostics.ProcessStartInfo]::new()
  $psi.FileName = $claudePath
  # UseShellExecute=$false is required to set a child-only environment; with no
  # stream redirected the child still inherits this console's stdin/stdout/stderr,
  # so interactive input, colour and TTY behaviour match a direct `& claude`.
  $psi.UseShellExecute = $false
  # Launch claude in the caller's current location. ProcessStartInfo defaults
  # WorkingDirectory to [Environment]::CurrentDirectory, which PowerShell does
  # NOT keep in sync with Set-Location - so without this the child, and the Pwsh
  # MCP that inherits its cwd, would run git and other cwd-relative commands
  # against the wrong directory (git log in the module repo, not the one the
  # user is sitting in). Start-Process used the PowerShell location by default;
  # this restores that. ProviderPath is the native filesystem path, cross-platform.
  $psi.WorkingDirectory = $PWD.ProviderPath
  foreach ($a in $argList) { [void]$psi.ArgumentList.Add([string]$a) }
  # The delta lands on the child only - the parent shell's $env:* is never
  # touched, so a later pwragent in the same shell starts clean. Environment
  # begins as a copy of this process's variables; a $null value removes the
  # variable from the child (so a profile can hide a parent ANTHROPIC_API_KEY
  # from a local-mode run), everything else is set or overridden.
  foreach ($key in $script:envDelta.Keys) {
      $value = $script:envDelta[$key]
      if ($null -eq $value) { [void]$psi.Environment.Remove($key) }
      else { $psi.Environment[$key] = [string]$value }
  }
  # Output must behave like any other native command - `$data = claude --print
  # ... | ConvertFrom-Json` captures, and lines appear as they are produced -
  # with no switch to pass and nothing to remember. The child's streams are
  # relayed through this pipeline in two cases.
  #
  # There is no real console to inherit. [Console]::IsOutputRedirected is the
  # test - the same one this user's profile branches on - and it is true for any
  # host whose stdout is a pipe: the Pwsh MCP server, `pwsh -File` with output
  # redirected, a hosted runspace. For the MCP server that stdout IS the
  # JSON-RPC pipe, so a child inheriting it writes inside the frame being sent
  # and the call returns nothing at all, not even output from statements either
  # side of it. A marker from the server used to answer this; the console test
  # covers every such host instead of the one we knew about.
  #
  # Or the run is non-interactive, so there is output to capture rather than a
  # terminal to drive. An interactive session at a real console is the only case
  # that keeps the handles, because that is the one case with a TUI to lose and
  # nothing to capture.
  #
  # Except when the caller states --input-format: then a host such as Happier
  # drives claude over stdio, writing messages to its stdin and reading NDJSON
  # from its stdout for the whole session. Relaying would close that stdin
  # before the first message and wrap the stdout, so the handles are inherited
  # and claude talks to the host directly.
  $script:nonInteractive = ($argList -contains '--print') -or ($argList -contains '-p')
  $script:noRealConsole = [System.Console]::IsOutputRedirected
  $script:hostDrivesStdio = $ClaudeArgs -contains '--input-format'
  $script:relayStreams = ($script:nonInteractive -or $script:noRealConsole) -and -not $script:hostDrivesStdio
  if ($script:relayStreams) {
      $relayReason = if ($script:nonInteractive) { '--print run' } else { 'no real console (stdout is redirected)' }
      Write-Verbose "Relaying the child's streams through this pipeline: $relayReason."
      $psi.RedirectStandardInput  = $true
      $psi.RedirectStandardOutput = $true
      $psi.RedirectStandardError  = $true
  }

  # -AttachTerminal: the Pwsh MCP server claude starts finds this id in its
  # environment and records it, and the terminal opened below waits for the
  # session that carries it. An id of its own, because claude's session id is not
  # known before it starts.
  $attachId = $null
  if ($AttachTerminal) {
      if ($script:relayStreams) {
          Write-Warning '-AttachTerminal needs an interactive session at a console; ignored.'
      } else {
          $attachId = [guid]::NewGuid().ToString('n')
          $psi.Environment['PWRAGENT_ATTACH_ID'] = $attachId
          # The session starts by listening to the terminal: claude takes a first bare argument as
          # its opening prompt and stays interactive. First in the list, where no option before it
          # can take it as its value.
          $psi.ArgumentList.Insert(0, 'Call the mcp__Pwsh__Listen tool now, before writing anything. A terminal is attached to the pwsh session of this conversation, and the user types to you there: Listen waits for a message. Answer each message with the mcp__Pwsh__Reply tool (its number, your answer), do the work it asks for, then call mcp__Pwsh__Listen again. Keep doing this until the user tells you here to stop.')
      }
  }

  # -Happier: happier starts claude itself, with the same arguments behind its own 'claude'.
  if ($Happier) {
      . (Join-Path $PSScriptRoot 'AgentCatalog.ps1')
      $happierPath = Get-HappierExecutable
      if (-not $happierPath) { Write-Error 'Happier is not installed. Run: Install-Agent -Companions'; return }
      Write-Verbose "Hosting claude in Happier: $happierPath"
      $psi.FileName = $happierPath
      $psi.ArgumentList.Insert(0, 'claude')
  }

  $proc = [System.Diagnostics.Process]::new()
  $proc.StartInfo = $psi

  if (-not $script:relayStreams) {
      [void]$proc.Start()
      if ($attachId) { Start-AttachedTerminal -AttachId $attachId }
      $proc.WaitForExit()
      $global:LASTEXITCODE = $proc.ExitCode
      return
  }

  # The two streams are kept apart, and only stdout reaches the pipeline. They
  # shared a queue once: claude's startup warnings then arrived as pipeline
  # items, and `| ConvertFrom-Json` died on the first one - 'Unexpected
  # character encountered while parsing value'.
  #
  # stderr goes to the warning stream, NOT Write-Host. It is diagnostics, so it
  # has to stay suppressible with -WarningAction, redirectable with 3>, and out
  # of the success stream. Write-Host bypasses all three, and in a hosted
  # runspace - which is exactly where this relay matters - it depends on what
  # the host does with the text rather than on a stream the caller controls.
  #
  # Both are read by events into queues that this thread drains while claude
  # runs, so output appears as it is produced rather than all at once on exit -
  # which is what keeps a piped reader streaming too. The queues are what make
  # that safe: an event handler runs in its own runspace and cannot write to
  # this pipeline. Reading one stream synchronously instead would deadlock as
  # soon as the other filled its buffer.
  # One place decides what a relayed stdout line becomes, so the drain loop and
  # the final sweep cannot disagree. A line that will not parse is passed
  # through rather than swallowed: claude can print something unexpected, and
  # losing it would be worse than a caller seeing a string among the objects.
  function Write-RelayedOutput([string]$Line) {
      if (-not $script:parseJson) { Write-Output $Line; return }
      try {
          Write-Output ($Line | ConvertFrom-Json)
      } catch {
          Write-Verbose "stdout line was not JSON, passing it through: $Line"
          Write-Output $Line
      }
  }

  [void]$proc.Start()

  # stderr is drained by .NET on a thread-pool thread, so it cannot fill its
  # buffer and deadlock the stdout read below. Deliberately NOT Register-ObjectEvent:
  # an -Action handler is dispatched by PowerShell's event queue, which is not
  # guaranteed to have run by the time a fast command has already exited - so the
  # output was simply lost. Measured on `claude --version`: 2 of 4 runs returned
  # nothing. The cost of doing it this way is that stderr arrives after stdout
  # rather than interleaved with it, which is the right trade for diagnostics.
  $stderrRead = $proc.StandardError.ReadToEndAsync()
  # claude waits on a redirected stdin for its prompt. The prompt is an argument
  # here, so close it at once rather than paying the timeout it otherwise spends
  # deciding nothing is coming.
  $proc.StandardInput.Close()

  # A blocking ReadLine hands over each line as claude flushes it, so output
  # streams to the pipeline as it is produced, with no polling and nothing left
  # unread when the process exits.
  while ($null -ne ($relayLine = $proc.StandardOutput.ReadLine())) {
      Write-RelayedOutput $relayLine
  }

  $proc.WaitForExit()
  foreach ($stderrLine in ($stderrRead.GetAwaiter().GetResult() -split "`r?`n")) {
      if (-not [string]::IsNullOrWhiteSpace($stderrLine)) { Write-Warning $stderrLine }
  }
  $global:LASTEXITCODE = $proc.ExitCode
}
