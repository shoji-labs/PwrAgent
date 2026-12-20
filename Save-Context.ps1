function Save-Context {
    <#
    .SYNOPSIS
        Serialize the session's context log and the variables it created to a
        clixml file, so a days-long investigation survives a session restart.

    .DESCRIPTION
        Writes two things:

        - The context log - every parked Command plus its live Output. The point
          is resumption: if the MCP server restarts, the agent reads the file to
          recover what was already done instead of re-running every discovery
          query.
        - The variables the session created. The MCP server's AddScript() runs
          in the runspace's global scope, so a bare '$x = 1' in a tool call is a
          global that outlives the call - and dies with the process. Those are
          usually the expensive part of a session: the measured sweep, the
          parsed config, the thing that took a minute to compute.

        CLIXML preserves type info and most live object graphs. Objects holding
        unserializable references survive as property bags on reimport; methods
        are gone, but the data an agent reads for the next hypothesis is there.

        Variables are classified, not blindly written - secrets by name, live
        handles by type, and anything oversized are skipped, each with a stated
        reason that travels in the file. Functions the session defined are
        saved too, as their definition text. See Get-PwrAgentSessionState.

    .PARAMETER Path
        Destination file. The default is one file per session, overwritten each
        time:
        $env:LOCALAPPDATA\PwrAgent\sessions\<CLAUDE_CODE_SESSION_ID>\context.clixml
        falling back to $env:LOCALAPPDATA\PwrAgent\context.clixml outside
        Claude Code. The parent directory is created if missing, and the write
        goes via a .tmp and a move so a kill mid-write cannot truncate the only
        copy. Pass -Path for a one-off snapshot you want to keep.

    .PARAMETER Depth
        Serialization depth. The default of 4 is a pragmatic choice for the
        shapes an agent actually parks (lists of pscustomobject, hashtables of
        primitives). Rich objects with deep reference graphs may need more;
        raising it blindly on arbitrary live objects can produce huge XML.

    .PARAMETER ExcludeVariables
        Save only the context log, as versions before 3.3 did.

    .PARAMETER MaxVariableKB
        Per-variable serialized size cap. Default 256 KB.

    .EXAMPLE
        Save-Context

    .EXAMPLE
        Save-Context -Path C:\dumps\hang-investigation.clixml -Depth 6

    .EXAMPLE
        (Save-Context).Manifest | Where-Object Status -eq 'Skipped'
        What did not make it into the file, and why.

    .OUTPUTS
        pscustomobject with Path (FileInfo), Entries, VariablesSaved,
        VariablesSkipped and Manifest.

    .LINK
        https://shoji-labs.github.io/docs/pwragent/save-context
    #>
    [CmdletBinding(HelpUri = 'https://shoji-labs.github.io/docs/pwragent/save-context')]
    param(
        [string]$Path,
        [int]$Depth = 4,
        [switch]$ExcludeVariables,
        [int]$MaxVariableKB = 256,

        # How many of the most recent entries keep their Output. Older entries
        # persist as what they are - an index of what ran: HistoryId, Timestamp,
        # Source, Command.
        #
        # Measured on a real 188-entry session: the log was 1888 KB of a 2349 KB
        # file, and 1708 KB of that was Output older than the last 50 calls.
        # Keeping all of it buys little, because the value of a parked result
        # decays fast and three separate properties already stop the log being a
        # reliable store - Format-Table parks layout, depth flattens graphs, and
        # the log is bounded at 500 entries. Anything that matters belongs in a
        # named variable, and this is what makes that true of the file rather
        # than merely advised in the skill.
        [int]$OutputHistory = 50
    )

    $entries = @($global:PwrAgentContext)
    $manifest = @()
    if (-not $ExcludeVariables) {
        $manifest = @(Get-PwrAgentSessionState -Depth $Depth -MaxVariableKB $MaxVariableKB)
    }

    if ($entries.Count -eq 0 -and $manifest.Count -eq 0) {
        Write-Warning 'Nothing to save: the context log is empty and no session variables were found.'
        return
    }

    if (-not $Path) {
        # One file per session, overwritten every time. Timestamped saves were
        # the obvious first idea and the wrong one: each save holds the whole
        # log, so a save every few calls would leave gigabytes of near
        # duplicates behind over a long session, and a reader would have to
        # guess which one was current.
        # GetFolderPath, not $env:LOCALAPPDATA: that variable exists only on
        # Windows, so on macOS and Linux the Join-Path failed, $Path stayed
        # empty, and the save landed as '.tmp' in whatever folder the session
        # was in. GetFolderPath gives %LOCALAPPDATA% on Windows too.
        $dir = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'PwrAgent'
        # Claude Code puts CLAUDE_CODE_SESSION_ID in the MCP server's
        # environment, and it is the same id the transcript is named after and
        # that 'claude --resume' takes - so filing the save under it means a
        # resumed session finds its own work rather than the newest stranger's.
        if ($env:CLAUDE_CODE_SESSION_ID) {
            $dir = Join-Path (Join-Path $dir 'sessions') $env:CLAUDE_CODE_SESSION_ID
        }
        $Path = Join-Path $dir 'context.clixml'
    }
    # An empty path would make the temporary file below '.tmp' in the current folder.
    if (-not $Path) { throw 'Save-Context has no destination: pass -Path.' }

    $parent = Split-Path -Parent $Path
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        $null = New-Item -ItemType Directory -Path $parent -Force
    }

    $saved = @($manifest | Where-Object { $_.Status -eq 'Saved' })

    # Redact on the way out, never in the live log: the agent is still working
    # with those objects, and a session that mutated its own history mid-run
    # would be a worse problem than the one this solves.
    $keepOutputFrom = $entries.Count - $OutputHistory
    $entries = @(for ($i = 0; $i -lt $entries.Count; $i++) {
        $e = $entries[$i]
        [pscustomobject]@{
            HistoryId = $e.HistoryId
            Timestamp = $e.Timestamp
            Source    = $e.Source
            Command   = Protect-PwrAgentSecret -Text ([string]$e.Command)
            # $null rather than a placeholder: a placeholder reads as data to
            # the next thing that projects from it. The envelope records the
            # policy, so an absence is explainable rather than mysterious.
            Output    = if ($i -ge $keepOutputFrom) { $e.Output } else { $null }
        }
    })
    # A variable is a PSVariable, not a name and a value: Description, Options
    # and Visibility are part of it, and dropping them meant a restored
    # variable came back subtly different from the one that was saved.
    $savedVars = @($saved | Where-Object { $_.Kind -eq 'Variable' } | ForEach-Object {
        [pscustomobject]@{
            Name        = $_.Name
            TypeName    = $_.TypeName
            SizeKB      = $_.SizeKB
            Description = $_.Description
            Options     = $_.Options
            Visibility  = $_.Visibility
            # Shape-based only here: the value is serialized XML, so an
            # assignment pattern has nothing to match, but a token held under
            # an innocent name still shows itself by its shape.
            Xml         = Protect-PwrAgentSecret -Text ([string]$_.Xml)
        }
    })

    # Functions persist as text, which is the better deal: a definition is
    # tiny, lossless, and restorable with Set-Item Function:\global:<name>.
    # What text cannot carry is a closure - a function that captured variables
    # comes back as its body alone.
    $savedFns = @($saved | Where-Object { $_.Kind -eq 'Function' } | ForEach-Object {
        [pscustomobject]@{
            Name       = $_.Name
            SizeKB     = $_.SizeKB
            Options    = $_.Options
            Visibility = $_.Visibility
            Definition = $_.Definition
        }
    })

    # A marked envelope rather than a bare array, so Import-Context can tell
    # this format from the pre-3.3 files that were just the entry list.
    $envelope = [pscustomobject]@{
        PwrAgentContextFile = 1
        SavedAt              = [datetime]::UtcNow
        MachineName          = $env:COMPUTERNAME
        ServerPid            = $PID
        Depth                = $Depth
        # So a restored entry with no Output is explainable rather than
        # mysterious.
        OutputHistory        = $OutputHistory
        # Materialize to a plain array: Export-Clixml handles List<T>, but the
        # array form is what Import-Clixml round-trips cleanly across editions.
        Context              = $entries
        # Each variable carries its own pre-serialized XML, which is what gives
        # per-variable isolation - one hostile object cannot spoil the file.
        Variables            = $savedVars
        Functions            = $savedFns
        Manifest             = @($manifest | Select-Object Kind, Name, TypeName, Status, Reason, SizeKB)
    }

    # Write beside the target and move into place. Every save overwrites the
    # only copy there is, so a process killed mid-write must not be able to
    # leave a truncated file where a good one was.
    $tmp = "$Path.tmp"
    $envelope | Export-Clixml -LiteralPath $tmp -Depth $Depth
    Move-Item -LiteralPath $tmp -Destination $Path -Force

    [pscustomobject]@{
        Path             = Get-Item -LiteralPath $Path
        Entries          = $entries.Count
        VariablesSaved   = $savedVars.Count
        FunctionsSaved   = $savedFns.Count
        Skipped          = @($manifest | Where-Object { $_.Status -ne 'Saved' }).Count
        Manifest         = $manifest
    }
}
