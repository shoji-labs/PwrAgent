function Import-Context {
    <#
    .SYNOPSIS
        Load a Save-Context file back - the parked results, and the variables
        the session had created - so a prior investigation is addressable again.

    .DESCRIPTION
        The pair to Save-Context. Recovers a session after an MCP restart, a
        reboot, or a handoff on disk. It is equally useful from an ordinary
        interactive pwsh: a human can rehydrate the agent's variables and poke
        at them by hand, which is the fastest way to check the agent's work.

            Import-Context -Latest -RestoreInPlace

        CLIXML brings Timestamp and Command back as their original types;
        Output and variable values come back as property bags - methods are
        gone, data is intact, which is what gets read from anyway.

        Variables are always loaded into $global:PwrAgentRestored as a
        hashtable, which clobbers nothing. -RestoreInPlace additionally
        recreates them under their original names, skipping any name already in
        use unless -Force is given. That default is deliberate: silently
        inheriting a previous session's stale objects causes worse confusion
        than it prevents.

        Files written before 3.3 were a bare entry array with no variables.
        They still import; the Variables fields come back empty.

    .PARAMETER Path
        A specific file written by Save-Context.

    .PARAMETER Latest
        Use the newest file for this session, falling back to the newest file
        for any session. Session identity comes from CLAUDE_CODE_SESSION_ID,
        which Claude Code sets in the MCP server's environment and keeps stable
        across 'claude --resume', so a resumed session finds its own file.

    .PARAMETER SessionId
        Look in a specific session's directory rather than this one's.

    .PARAMETER Mode
        Append (default) adds the imported entries after any currently in
        $global:PwrAgentContext, so a mid-session recovery does not lose work
        already done. Replace discards the current list first; use it on a cold
        restart when there is nothing worth keeping.

    .PARAMETER RestoreInPlace
        Also recreate the saved variables as globals under their own names.

    .PARAMETER Force
        With -RestoreInPlace, overwrite names that already exist.

    .EXAMPLE
        Import-Context -Latest -RestoreInPlace
        What a human runs in a fresh pwsh to inspect what the agent built.

    .EXAMPLE
        Import-Context -Latest
        Non-destructive: everything lands in $global:PwrAgentRestored.

    .EXAMPLE
        (Import-Context -Latest).Skipped
        What the save could not keep, and why.

    .OUTPUTS
        pscustomobject with Path, Imported, Mode, TotalNow, VariablesLoaded,
        VariablesRestored, Skipped.

    .LINK
        https://shoji-labs.github.io/docs/pwragent/import-context
    #>
    [CmdletBinding(DefaultParameterSetName = 'Latest', HelpUri = 'https://shoji-labs.github.io/docs/pwragent/import-context')]
    param(
        [Parameter(Mandatory, ParameterSetName = 'Path', Position = 0)]
        [string]$Path,

        [Parameter(ParameterSetName = 'Latest')]
        [switch]$Latest,

        [Parameter(ParameterSetName = 'Latest')]
        [string]$SessionId,

        [ValidateSet('Append', 'Replace')]
        [string]$Mode = 'Append',

        [switch]$RestoreInPlace,

        [switch]$Force
    )

    if ($PSCmdlet.ParameterSetName -eq 'Latest') {
        # The same root Save-Context writes to; $env:LOCALAPPDATA exists only on Windows.
        $root = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'PwrAgent'
        if (-not $SessionId) { $SessionId = $env:CLAUDE_CODE_SESSION_ID }

        $candidates = @()
        if ($SessionId) {
            $dir = Join-Path (Join-Path $root 'sessions') $SessionId
            $candidates = @(Get-ChildItem -LiteralPath $dir -Filter '*.clixml' -File -ErrorAction SilentlyContinue)
            if ($candidates.Count -gt 0) {
                Write-Verbose "Using this session's directory: $dir"
            } else {
                Write-Verbose "No files for session $SessionId; widening to every session."
            }
        }
        if ($candidates.Count -eq 0) {
            # Both layouts: per-session subdirectories, and the flat
            # context-<stamp>.clixml files written before 3.3.
            $candidates = @(Get-ChildItem -Path $root -Filter '*.clixml' -File -Recurse -ErrorAction SilentlyContinue)
        }
        if ($candidates.Count -eq 0) {
            throw "No saved context found under $root. Pass -Path, or run Save-Context first."
        }
        $Path = ($candidates | Sort-Object LastWriteTime -Descending | Select-Object -First 1).FullName
        Write-Verbose "Newest save: $Path"
    }

    if (-not (Test-Path -LiteralPath $Path)) {
        throw "File not found: $Path"
    }

    $raw = Import-Clixml -LiteralPath $Path

    # Tell the 3.3 envelope from the pre-3.3 bare array.
    $isEnvelope = $null -ne ($raw.PSObject.Properties['PwrAgentContextFile'])
    if ($isEnvelope) {
        # Filtered on a property every real record has, not on truthiness.
        # Two shapes slip past a truthiness test, and both were observed:
        #
        # - A missing property. A 3.3 envelope has no Functions at all, and
        #   @($null) is an array of ONE $null - so the restore loop ran once
        #   with an empty name, Test-Path 'Function:\' answered true for the
        #   drive root, and it reported a conflict with a function called ''.
        # - A section that was $null when written by a [pscustomobject] cast of
        #   an ordered dictionary. That serializes as an empty <Obj>, not as
        #   <Nil/>, and imports as a real but propertyless PSCustomObject:
        #   truthy, nameless, and fatal to $_.Xml with "Root element is
        #   missing".
        $incoming  = @($raw.Context   | Where-Object { $_.PSObject.Properties['Command'] })
        $variables = @($raw.Variables | Where-Object { $_.Name })
        $functions = @($raw.Functions | Where-Object { $_.Name })
        $skipped   = @($raw.Manifest | Where-Object { $_.Status -ne 'Saved' })
    } else {
        Write-Verbose 'Pre-3.3 file: entries only, no variables.'
        $incoming  = @($raw)
        $variables = @()
        $functions = @()
        $skipped   = @()
    }

    if (-not $global:PwrAgentContext) {
        $global:PwrAgentContext = [System.Collections.Generic.List[pscustomobject]]::new()
    }
    if ($Mode -eq 'Replace') { $global:PwrAgentContext.Clear() }
    foreach ($e in $incoming) { $null = $global:PwrAgentContext.Add($e) }

    # The 500-entry bound in Add-PwrAgentContextEntry exists so a long
    # session's accumulated live objects do not grow without limit; a recovery
    # that pushes past the bound evicts the oldest entries just as a normal call
    # would, so the invariant holds.
    while ($global:PwrAgentContext.Count -gt 500) {
        $global:PwrAgentContext.RemoveAt(0)
    }

    # Always non-destructive: a bag the caller can read without anything in the
    # current session changing underneath it.
    if (-not $global:PwrAgentRestored) { $global:PwrAgentRestored = @{} }
    $restored = 0
    foreach ($v in $variables) {
        try {
            $value = [System.Management.Automation.PSSerializer]::Deserialize($v.Xml)
        } catch {
            Write-Warning "Could not deserialize '$($v.Name)': $($_.Exception.Message)"
            continue
        }
        $global:PwrAgentRestored[$v.Name] = $value

        if ($RestoreInPlace) {
            $exists = $null -ne (Get-Variable -Name $v.Name -Scope Global -ErrorAction SilentlyContinue)
            if ($exists -and -not $Force) {
                Write-Warning "Not overwriting existing `$global:$($v.Name) - pass -Force, or read it from `$global:PwrAgentRestored."
                continue
            }
            # New-Variable -Force, not Set-Variable: a variable is a PSVariable,
            # so Description, Options and Visibility are part of what was saved
            # and Set-Variable would recreate only half of it.
            $args = @{ Name = $v.Name; Value = $value; Scope = 'Global'; Force = $true }
            if ($v.Description) { $args.Description = $v.Description }
            if ($v.Visibility)  { $args.Visibility  = $v.Visibility }
            if ($v.Options -and $v.Options -ne 'None') { $args.Option = $v.Options }
            New-Variable @args
            $restored++
        }
    }

    # Functions restore from text into the Function: drive. Scope is explicit:
    # a tool call's AddScript() runs in the global scope, so that is where the
    # agent's functions were and where they belong again.
    $fnRestored = 0
    foreach ($f in $functions) {
        $exists = Test-Path -LiteralPath "Function:\$($f.Name)"
        if ($exists -and -not $Force) {
            Write-Warning "Not overwriting existing function '$($f.Name)' - pass -Force."
            continue
        }
        try {
            Set-Item -LiteralPath "Function:\global:$($f.Name)" -Value $f.Definition
            if ($f.Options -and $f.Options -ne 'None') {
                Set-Item -LiteralPath "Function:\global:$($f.Name)" -Options $f.Options -ErrorAction SilentlyContinue
            }
            $fnRestored++
        } catch {
            Write-Warning "Could not restore function '$($f.Name)': $($_.Exception.Message)"
        }
    }

    # Provenance, kept for the life of the session. Restored variables are a
    # SNAPSHOT, and for anything describing live state - VRAM, process lists,
    # git status - a stale snapshot under a familiar name is worse than an
    # absent one. The resume footer says the age once, forty calls ago; this is
    # the thing that can still be asked.
    if ($isEnvelope) {
        $global:PwrAgentRestoredFrom = [pscustomobject]@{
            Path         = $Path
            SavedAt      = $raw.SavedAt
            AgeAtRestore = if ($raw.SavedAt) { [math]::Round(((Get-Date).ToUniversalTime() - $raw.SavedAt.ToUniversalTime()).TotalMinutes) } else { $null }
            RestoredAt   = [datetime]::UtcNow
            # ForEach-Object, not member enumeration: @(@().Name) is an array
            # of one $null, so an empty section reported itself as one nameless
            # thing restored. Same trap as the envelope sections above.
            Names        = @($variables | ForEach-Object Name)
            Functions    = @($functions | ForEach-Object Name)
            InPlace      = [bool]$RestoreInPlace
            # Entries older than this kept their Command and lost their Output,
            # by design - the variables are the state, the log is the index.
            OutputHistory = $raw.OutputHistory
        }
    }

    if ($variables.Count -gt 0 -and -not $RestoreInPlace) {
        Write-Verbose "$($variables.Count) variables are in `$global:PwrAgentRestored; -RestoreInPlace recreates them by name."
    }

    [pscustomobject]@{
        Path              = $Path
        Imported          = $incoming.Count
        Mode              = $Mode
        TotalNow          = $global:PwrAgentContext.Count
        VariablesLoaded   = $variables.Count
        VariablesRestored = $restored
        FunctionsLoaded   = $functions.Count
        FunctionsRestored = $fnRestored
        Skipped           = $skipped
    }
}
