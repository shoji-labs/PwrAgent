function Invoke-SessionScript {
    # Runs McpServer\Session\<Name>.ps1 inside the session runspace. Those files are code the session itself
    # needs (the context log, the job helpers, the baselines); keeping them as real scripts means they can be
    # read and parse-checked instead of living in here-strings.
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Name, [int]$TimeoutSeconds = 30)

    $path = Join-Path $script:McpServerRoot "Session\$Name.ps1"
    Invoke-InSession -Internal -TimeoutSeconds $TimeoutSeconds -Code (Get-Content -LiteralPath $path -Raw)
}

function Initialize-SessionRunspace {
    [CmdletBinding()]
    param()

    if ($script:ComputerName) {
        Write-Diag "Opening session runspace on $script:ComputerName over ssh."
        $script:Runspace = New-RemoteSessionRunspace
    } else {
        Write-Diag 'Creating session runspace.'
        $iss = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault2()
        $rs = [runspacefactory]::CreateRunspace($iss)
        # ReuseThread keeps thread affinity stable across calls, which
        # matters for anything holding thread-local state.
        $rs.ThreadOptions = [System.Management.Automation.Runspaces.PSThreadOptions]::ReuseThread
        $rs.Open()
        $script:Runspace = $rs
    }

    # Must be set by running code in the runspace, not via
    # SessionStateProxy: the proxy write does not survive into the
    # scope AddScript() runs in, which leaves the SDK default of Stop
    # and turns every non-terminating error into a thrown exception.
    $null = Invoke-InSession -Internal -Code '$global:ErrorActionPreference = "Continue"' -TimeoutSeconds 30

    # The context log (entry shape is PwrCortex's, deliberately) and the job helpers. Both are defined
    # before the profile runs so they are part of the baseline, not mistaken for the agent's own work.
    $null = Invoke-SessionScript 'ContextLog'
    $null = Invoke-SessionScript 'Jobs'
    $null = Invoke-SessionScript 'Terminal'

    $profilesToSource = Resolve-ProfilesToSource
    if (-not $profilesToSource) {
        Write-Diag 'Starting runspace without a profile.'
    }
    foreach ($profileToSource in $profilesToSource) {
        # The existence check runs in the session: for a remote server the profile is on the other machine.
        Write-Diag "Sourcing profile into runspace: $profileToSource"
        $quoted = "'$($profileToSource.Replace("'","''"))'"
        $res = Invoke-InSession -Internal -Code "if (Test-Path -LiteralPath $quoted) { . $quoted }" -TimeoutSeconds 180
        if ($res.HadError) {
            Write-Diag -Level WARN "Profile sourced with errors; session is still usable. $($res.Text)"
        }
    }

    # Start where the client started, not in the module directory. A remote session keeps its own home.
    if (-not $script:ComputerName) {
        $null = Invoke-InSession -Internal -Code "Set-Location -LiteralPath '$($PWD.Path.Replace("'","''"))'" -TimeoutSeconds 30
    }

    # Taken AFTER the profile chain has run and before the agent has touched anything: "what the agent
    # created" is precisely the globals and functions absent from these sets.
    $null = Invoke-SessionScript 'Baseline'
    Write-Diag 'Variable and function baselines recorded.'

    # Auto-restore, but ONLY from this session's own file (CLAUDE_CODE_SESSION_ID is stable across
    # 'claude --resume'). Done AFTER the baseline on purpose: restored variables then count as session
    # state and are included in the next save.
    if (-not $script:NoAutoRestore) {
        $res = Invoke-SessionScript 'Restore' -TimeoutSeconds 120
        # '(no output)' is this server's own placeholder for an empty
        # result, not a message. Without this guard a cold start
        # announces "[resumed: (no output)]" to the agent.
        $notice = ([string]$res.Text).Trim()
        if ($notice -eq '(no output)') { $notice = '' }
        if ($notice) {
            $script:ResumeNotice = $notice
            Write-Diag "Resumed: $notice"
        } else {
            Write-Diag 'No prior save for this session id; starting cold.'
        }
    }

    # Last, so a terminal that attaches never finds a session that is still being built.
    Publish-SessionRunspace -ProfilesSourced $profilesToSource
}
