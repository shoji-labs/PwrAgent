function Set-ClaudeConfig {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [string]$HomeDir = [System.Environment]::GetFolderPath('UserProfile'),

        # Install the PreToolUse hooks that refuse the built-in shell and echo
        # each session command to the user. Opt-in: see the note below them.
        [switch]$ForceShellThroughMcp,

        # Shared settings passed to claude with --settings. What it already sets
        # is not written into ~/.claude/settings.json as well.
        [string]$SharedSettingsPath
    )

    $shared = @{}
    if ($SharedSettingsPath) {
        try {
            $shared = Get-Content -LiteralPath $SharedSettingsPath -Raw | ConvertFrom-Json -AsHashtable
        } catch {
            Write-Warning "Could not parse '$SharedSettingsPath': $_. Ignoring it here."
        }
        if (-not $shared) { $shared = @{} }
    }
    $sharedDeny = @(if ($shared['permissions']) { $shared['permissions']['deny'] })

    $settingsPath = Join-Path $HomeDir '.claude' 'settings.json'
    Write-Verbose "Checking Claude settings at '$settingsPath'."

    $settings = if (Test-Path $settingsPath) {
        try {
            Get-Content $settingsPath -Raw | ConvertFrom-Json -AsHashtable
        } catch {
            Write-Warning "Could not parse '$settingsPath': $_. Starting with empty settings."
            @{}
        }
    } else {
        @{}
    }

    $changed = $false

    if ($shared['defaultShell'] -eq 'powershell') {
        Write-Verbose "defaultShell comes from the shared settings."
    } elseif ($settings['defaultShell'] -ne 'powershell') {
        Write-Verbose "Setting defaultShell to 'powershell'."
        $settings['defaultShell'] = 'powershell'
        $changed = $true
    } else {
        Write-Verbose "defaultShell already 'powershell'; no changes needed."
    }

    # Deny the Bash tool and the built-in PowerShell tool outright, leaving
    # mcp__Pwsh__Exec as the only shell. A withheld tool also drops its
    # description from every request, and the PowerShell tool's own text
    # ("use this for terminal operations") is what pulled sessions off the MCP.
    #
    # The core directives already ban them, but a directive is advice the model
    # weighs against the rest of its context - and Claude Code's
    # bypass-permissions mode injects a block instructing it to prefer the Bash
    # tool for reads, searches and edits over the dedicated file tools. That is
    # how the ban loses an argument it should never be in. A permission rule is
    # not advice: the harness withholds the tool, so there is nothing left to
    # override.
    #
    # A rule, NOT a PreToolUse hook. The hooks below cost a pwsh process per
    # tool call - the reason they are opt-in - and need fail-open logic. A
    # blanket tool ban needs neither. The cost: when the MCP server is down the
    # session has no shell until mcp__Pwsh__Reset brings it back, which is what
    # the directives already say.
    #
    # Merge rather than assign: any other deny rule, from this module or added
    # by hand, has to survive.
    if (-not $settings['permissions']) { $settings['permissions'] = @{} }
    $deny = @($settings['permissions']['deny'] | Where-Object { $_ })
    # The built-in PowerShell tool is denied by its hook (hooks\Deny-BuiltinShell.ps1), not by a deny rule: the
    # hook allows the one command that resets the Pwsh MCP server, and the rule would block that too.
    foreach ($tool in 'Bash') {
        if ($sharedDeny -contains $tool) {
            Write-Verbose "$tool is denied by the shared settings."
        } elseif ($deny -notcontains $tool) {
            Write-Verbose "Denying the $tool tool via permissions.deny."
            $deny += $tool
            $settings['permissions']['deny'] = $deny
            $changed = $true
        } else {
            Write-Verbose "$tool already denied; no changes needed."
        }
    }

    # Force the persistent session to be the shell: a PreToolUse hook that
    # refuses the built-in PowerShell tool while the MCP server is running. The
    # hook fails open, so a missing or crashed server never leaves the session
    # without a shell.
    #
    # The matcher is 'PowerShell' because that is the tool this hook guards.
    # CLAUDE_CODE_USE_POWERSHELL_TOOL does NOT rename Bash to PowerShell - it
    # offers the PowerShell tool ALONGSIDE Bash, and both appear in the same
    # session. Bash is handled above by a deny rule, which is why this hook does
    # not need a 'Bash' matcher and an earlier one here achieved nothing.
    # Two hooks: one refuses the built-in shell, one shows the user the code the
    # session is about to run, since Claude Code renders an MCP call as
    # "Calling Pwsh..." with no visible input.
    # OFF BY DEFAULT, and only installed with -ForceShellThroughMcp. Measured on
    # a real session, every hook invocation added tens of seconds to each tool
    # call - the scripts themselves run in 0.4s, so the cost is in how the hook
    # is invoked and is not yet understood. Until it is, nobody pays it by
    # default. When off, any entry this module wrote before is removed again.
    $ourHooks = @(
        # Opt-in, not default. The script itself runs in about 40 ms when stdin
        # is piped and closed, but invoked as a real hook it has been measured
        # at 31 and 37 seconds for a one-line command. The cause is in how the
        # hook is invoked, not in the script, and until that is understood this
        # costs far more than the one line of output it buys.
        @{ Matcher = 'mcp__Pwsh__Exec'; Script = 'Show-PwshCommand.ps1'; Always = $false }

        # Opt-in: this one has teeth. It refuses the built-in shell outright.
        @{ Matcher = 'PowerShell'; Script = 'Deny-BuiltinShell.ps1'; Always = $true }
    )
    $ourScriptNames = @($ourHooks | ForEach-Object { $_.Script })
    $present = @($ourHooks |
        Where-Object { $_.Always -or $ForceShellThroughMcp } |
        Where-Object { Test-Path -LiteralPath (Join-Path $PSScriptRoot 'hooks' $_.Script) })

    $existingPreToolUse = @()
    if ($settings['hooks'] -and $settings['hooks']['PreToolUse']) {
        $existingPreToolUse = @($settings['hooks']['PreToolUse'])
    }

    if ($present -or $existingPreToolUse) {
        if (-not $settings['hooks']) { $settings['hooks'] = @{} }

        # Keep every entry that is not ours, so hooks added elsewhere survive,
        # and a module that moved repoints instead of accumulating duplicates.
        $otherEntries = @($existingPreToolUse | Where-Object {
            $commands = @($_.hooks | ForEach-Object { $_.command }) -join ' '
            -not ($ourScriptNames | Where-Object { $commands -like "*$_*" })
        })
        $ourEntries = @($present | ForEach-Object {
            $script = Join-Path $PSScriptRoot 'hooks' $_.Script
            @{
                matcher = $_.Matcher
                hooks   = @(@{ type = 'command'; command = "pwsh -NoProfile -File `"$script`"" })
            }
        })
        $desired = @($otherEntries) + $ourEntries

        $before = ($settings['hooks']['PreToolUse'] | ConvertTo-Json -Depth 10 -Compress)
        $after = ($desired | ConvertTo-Json -Depth 10 -Compress)
        if ($before -ne $after) {
            Write-Verbose "Installing the PreToolUse hook that forces mcp__Pwsh__Exec."
            $settings['hooks']['PreToolUse'] = $desired
            $changed = $true
        } else {
            Write-Verbose "PreToolUse hook already current; no changes needed."
        }
    }

    # SubagentStart: a subagent does not inherit --append-system-prompt, so this
    # hook hands it CLAUDE-core.md as context when it starts. Always on: it runs
    # once per subagent, not per tool call, so the per-call cost noted above does
    # not apply. Entries that are not ours are kept.
    $subagentScript = Join-Path $PSScriptRoot 'hooks' 'Add-PwshDirectiveToSubagent.ps1'
    if (Test-Path -LiteralPath $subagentScript) {
        if (-not $settings['hooks']) { $settings['hooks'] = @{} }
        $existingStart = @($settings['hooks']['SubagentStart'] | Where-Object { $_ })
        $otherStart = @($existingStart | Where-Object {
            -not ((@($_.hooks | ForEach-Object { $_.command }) -join ' ') -like '*Add-PwshDirectiveToSubagent*')
        })
        $desiredStart = @($otherStart) + @{
            hooks = @(@{ type = 'command'; command = "pwsh -NoProfile -File `"$subagentScript`"" })
        }
        if (($existingStart | ConvertTo-Json -Depth 10 -Compress) -ne ($desiredStart | ConvertTo-Json -Depth 10 -Compress)) {
            Write-Verbose "Installing the SubagentStart hook that gives subagents the core directives."
            $settings['hooks']['SubagentStart'] = $desiredStart
            $changed = $true
        } else {
            Write-Verbose "SubagentStart hook already current; no changes needed."
        }
    }

    if ($changed -and $PSCmdlet.ShouldProcess($settingsPath, 'Write Claude settings')) {
        $dir = Split-Path $settingsPath
        if (-not (Test-Path $dir)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
        $settings | ConvertTo-Json -Depth 10 | Set-Content $settingsPath -Encoding UTF8
        Write-Verbose "Wrote updated settings to '$settingsPath'."
    }
}
