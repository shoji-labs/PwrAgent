# The PSSession to each server this shell has attached to, by server process id. Leaving an attached
# session with 'exit' keeps its connection, so entering again is immediate and finds the same runspace.
$script:AttachedPwshSessions = @{}

function Connect-ClaudePwshSession {
    # Opens a PSSession into the server process and prepares the runspace it gets there.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Session,
        [switch]$NoProfile,

        # How long to wait for a server that is still starting to publish its session.
        [int]$WaitSeconds = 0
    )

    $connection = [System.Management.Automation.Runspaces.NamedPipeConnectionInfo]::new([int]$Session.Id)
    # In milliseconds. The pipe serves one client at a time, so without a limit a second terminal
    # would wait for as long as the first stays attached.
    $connection.OpenTimeout = 10000
    # With this shell's host: a runspace opened without one runs commands and discards their output.
    # With a type table: without one, Tab completes nothing, because the completion result that comes
    # back from the runspace cannot be deserialized.
    $runspace = [runspacefactory]::CreateRunspace($connection, $Host, [System.Management.Automation.Runspaces.TypeTable]::LoadDefaultTypeFiles())
    $runspace.Open()
    $attached = [System.Management.Automation.Runspaces.PSSession]::Create($runspace, 'NamedPipe', $PSCmdlet)
    $attached.Name = "Claude $($Session.Id)"

    $waited = [System.Diagnostics.Stopwatch]::StartNew()
    do {
        $isPublished = Invoke-Command -Session $attached -ScriptBlock { [bool][AppDomain]::CurrentDomain.GetData('PwrAgent.PwshSession') }
        if ($isPublished -or $waited.Elapsed.TotalSeconds -ge $WaitSeconds) { break }
        Start-Sleep -Milliseconds 500
    } while ($true)
    if (-not $isPublished) {
        Remove-PSSession -Session $attached
        throw "The Pwsh MCP server in process $($Session.Id) has not published its session: it is still starting, or it runs a PwrAgent from before Enter-ClaudePwshSession (reconnect it with /mcp)."
    }
    Write-Verbose "Preparing the attached runspace in process $($Session.Id)$(if (-not $NoProfile) { ' (sourcing profiles)' })."
    # $args, not param(): the block runs in the runspace's global scope, where a parameter would stay
    # behind as a variable.
    Invoke-Command -Session $attached -ArgumentList ([bool]$NoProfile), ([string]$Session.Name) -ScriptBlock {
        . ([AppDomain]::CurrentDomain.GetData('PwrAgent.PwshSession').AttachScript) -NoProfile:$args[0] -Title $args[1]
    } | Out-Host
    $attached
}

function Start-AgentProgressMirror {
    <#
    .SYNOPSIS
        Shows in this console's tab whether the agent of the entered session is working.
    .DESCRIPTION
        The server keeps a marker file while its agent works. A thread of this shell follows it and
        writes the terminal's progress sequence to the console, until the session is left. A terminal
        that does not know the sequence ignores it.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][int]$ProcessId)

    $mirror = [powershell]::Create()
    $null = $mirror.AddScript({
        param($ProcessId, $ConsoleHost, $Marker)
        # 'ESC ] 9 ; 4 ; state BEL' is the progress sequence of Windows Terminal, ConEmu and others: state 3 is
        # the indeterminate ring, 0 removes it. 27 is ESC and 7 is BEL.
        $progressOn = "$([char]27)]9;4;3$([char]7)"
        $progressOff = "$([char]27)]9;4;0$([char]7)"
        $shown = $false
        try {
            while ($ConsoleHost.IsRunspacePushed -and (Get-Process -Id $ProcessId -ErrorAction Ignore)) {
                $working = [System.IO.File]::Exists($Marker)
                if ($working -ne $shown) {
                    [Console]::Write($(if ($working) { $progressOn } else { $progressOff }))
                    $shown = $working
                }
                # 300 ms: the indicator follows the agent without a visible lag.
                Start-Sleep -Milliseconds 300
            }
        } finally {
            if ($shown) { [Console]::Write($progressOff) }
        }
    }).AddArgument($ProcessId).AddArgument($Host).AddArgument((Get-AgentWorkingMarkerPath -ProcessId $ProcessId))
    $null = $mirror.BeginInvoke()
}

function Enter-ClaudePwshSession {
    <#
    .SYNOPSIS
        Opens an interactive prompt inside the pwsh process of a Claude Code session's Pwsh MCP server.
    .DESCRIPTION
        The prompt is a real Enter-PSSession: 'exit' returns to this shell. It runs in a runspace of its
        own inside the server process, with $PROFILE defined and the profiles the agent's session sourced
        already loaded. Environment variables are shared with the agent; variables, functions and the
        location are not. Inside, two commands reach the agent:

            ics { ... }      Invoke-ClaudePwshSession: runs the block in the agent's own runspace, where
                             its variables live, and returns live objects.
            hey <message>    Start-Thinking: sends the agent a message and returns a job; the answer
                             is shown above the next prompt. -Wait waits for the answer instead.

        The prompt is the one the profile defines, with two glyphs added to it (a robot for the agent's session, then a cloud for a model behind the API or a house for a local one); the console title is
        the session's name. What the agent sends is shown above the next prompt.

        The agent's tool calls and 'ics' take turns: each waits while the other runs.
    .PARAMETER Name
        The session's name as Get-ClaudePwshSession shows it. Wildcards are allowed; it must match one
        session. Without it, the only running session is entered.
    .PARAMETER Id
        The server's process id, for when two sessions share a name.
    .PARAMETER AttachId
        Enters the session that 'claude -AttachTerminal' is starting, waiting for it to come up. That
        switch runs this for you in a new window.
    .PARAMETER WaitSeconds
        With -AttachId, how long to wait for the session. claude starts its servers after its own
        startup, so the default allows for a slow one.
    .PARAMETER ExitOnLeave
        Close this shell when the session is left with 'exit', for a console opened only to hold it.
    .PARAMETER NoProfile
        Do not source the profiles into the attached runspace.
    .EXAMPLE
        Enter-ClaudePwshSession
    .EXAMPLE
        Enter-ClaudePwshSession *remoting*

    .LINK
        https://shoji-labs.github.io/docs/pwragent/enter-claudepwshsession
    #>
    [CmdletBinding(DefaultParameterSetName = 'Name', HelpUri = 'https://shoji-labs.github.io/docs/pwragent/enter-claudepwshsession')]
    param(
        [Parameter(Position = 0, ParameterSetName = 'Name')][SupportsWildcards()][string]$Name = '*',
        [Parameter(Mandatory, ParameterSetName = 'Id')][int]$Id,
        [Parameter(Mandatory, ParameterSetName = 'AttachId')][string]$AttachId,
        [Parameter(ParameterSetName = 'AttachId')][int]$WaitSeconds = 120,
        [switch]$NoProfile,
        [switch]$ExitOnLeave
    )

    # PSSession.Create, which makes a session out of a named-pipe runspace, arrived in 7.3.
    if ($PSVersionTable.PSVersion -lt [version]'7.3') { throw 'Enter-ClaudePwshSession needs PowerShell 7.3 or later.' }

    $connectWaitSeconds = 0
    if ($PSCmdlet.ParameterSetName -eq 'AttachId') {
        Write-Host "Waiting for the Claude session to start its Pwsh MCP server (up to $WaitSeconds s)."
        $waited = [System.Diagnostics.Stopwatch]::StartNew()
        do {
            $matching = @(Get-ClaudePwshSession | Where-Object AttachId -EQ $AttachId)
            if ($matching.Count -gt 0 -or $waited.Elapsed.TotalSeconds -ge $WaitSeconds) { break }
            Start-Sleep -Milliseconds 500
        } while ($true)
        if ($matching.Count -eq 0) { throw "No Pwsh MCP server started within $WaitSeconds s. Is the Pwsh server registered (Register-PwshSessionMcp)?" }
        # The record appears before the profiles have loaded; the rest of the time is for that.
        $connectWaitSeconds = [math]::Max(1, $WaitSeconds - [int]$waited.Elapsed.TotalSeconds)
    } else {
        $sessions = @(Get-ClaudePwshSession)
        $matching = @(if ($PSCmdlet.ParameterSetName -eq 'Id') { $sessions | Where-Object Id -EQ $Id } else { $sessions | Where-Object { $_.Name -like $Name } })
    }
    if ($matching.Count -eq 0) { throw 'No running Pwsh MCP session matches. Get-ClaudePwshSession lists them.' }
    if ($matching.Count -gt 1) {
        $listed = ($matching | ForEach-Object { "'$($_.Name)' (-Id $($_.Id))" }) -join ', '
        throw "More than one session matches: $listed."
    }
    $session = $matching[0]
    # A process that connects to its own pipe hangs, and takes the pipe with it for every later client.
    if ($session.Id -eq $PID) { throw 'This shell is that session. Enter it from another terminal.' }

    $attached = $script:AttachedPwshSessions[$session.Id]
    if ($attached -and $attached.Runspace.RunspaceStateInfo.State -ne 'Opened') {
        Remove-PSSession -Session $attached
        $attached = $null
    }
    if (-not $attached) {
        $attached = Connect-ClaudePwshSession -Session $session -NoProfile:$NoProfile -WaitSeconds $connectWaitSeconds
        $script:AttachedPwshSessions[$session.Id] = $attached
    }
    Enter-PSSession -Session $attached
    if ($Host.IsRunspacePushed) { Start-AgentProgressMirror -ProcessId $session.Id }
    if ($ExitOnLeave -and $Host.IsRunspacePushed) {
        # The idle event is raised in this shell once its own prompt is back, which is when the session
        # has been left.
        $null = Register-EngineEvent -SourceIdentifier PowerShell.OnIdle -Action {
            if (-not $Host.IsRunspacePushed) { [Environment]::Exit(0) }
        }
    }
}
