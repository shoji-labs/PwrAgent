# What the server does so that a terminal can attach to the session with Enter-ClaudePwshSession.
#
# pwsh serves every process over a named pipe (the one Enter-PSHostProcess uses), and a terminal that
# connects there gets a NEW runspace in this process, not the session runspace. So the server publishes
# the session runspace where any runspace of the process can find it (AppDomain data), with a gate both
# sides take before they run anything in it, and writes a record file so the terminal can find the process.

$script:AttachDataName = 'PwrAgent.PwshSession'

# How long one Listen call waits for a message, in seconds. An hour: each call that ends with nothing
# costs the agent a turn, and the wait ends early anyway when a message or another request arrives.
$script:ListenSeconds = 3600

function Get-PwshSessionRecordDirectory {
    # One <pid>.json per running server. GetFolderPath, not $env:LOCALAPPDATA, which exists only on
    # Windows (see Save-Context).
    Join-Path (Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'PwrAgent') 'servers'
}

function Write-PwshSessionRecord {
    # What Get-ClaudePwshSession lists. The start time travels with the pid because a pid is reused:
    # a record whose process started at another time belongs to a server that is gone.
    [CmdletBinding()]
    param()

    $directory = Get-PwshSessionRecordDirectory
    if (-not (Test-Path -LiteralPath $directory)) { $null = New-Item -ItemType Directory -Path $directory -Force }
    $projectDirectory = $env:CLAUDE_PROJECT_DIR
    if (-not $projectDirectory) { $projectDirectory = (Get-Location).Path }
    $record = [ordered]@{
        ProcessId        = $PID
        StartTimeTicks   = (Get-Process -Id $PID).StartTime.ToUniversalTime().Ticks
        SessionId        = $env:CLAUDE_CODE_SESSION_ID
        ProjectDirectory = $projectDirectory
        ComputerName     = $script:ComputerName
        AttachId         = $script:AttachId
    }
    # Written beside the target and moved, so a reader never sees half a file.
    $path = Join-Path $directory "$PID.json"
    $record | ConvertTo-Json | Set-Content -LiteralPath "$path.tmp" -Encoding utf8
    Move-Item -LiteralPath "$path.tmp" -Destination $path -Force
    Write-Diag "Session record written: $path"
}

function Remove-PwshSessionRecord {
    [CmdletBinding()]
    param()

    $path = Join-Path (Get-PwshSessionRecordDirectory) "$PID.json"
    if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
    Remove-Item -LiteralPath (Get-AgentWorkingMarkerPath) -Force -ErrorAction Ignore
}

function Publish-SessionRunspace {
    # Called each time a session runspace is ready, so an attached terminal follows a Reset. The gate,
    # the inbox, the terminal list and the messages awaiting an answer are the server's own and stay the
    # same objects across a Reset.
    [CmdletBinding()]
    param([string[]]$ProfilesSourced = @())

    $published = @{
        Runspace        = $script:Runspace
        Gate            = $script:SessionGate
        Inbox           = $script:TerminalInbox
        Terminals       = $script:AttachedTerminals
        AwaitingAnswer  = $script:MessagesAwaitingAnswer
        MessageNumber   = $script:TerminalMessageNumber
        # What Enable-ClaudeLocalModel sets for a session that runs on a local model.
        LocalModel      = [bool]$env:ANTHROPIC_BASE_URL
        AttachScript    = Join-Path (Join-Path $script:McpServerRoot 'Attach') 'Initialize-AttachedRunspace.ps1'
        ProfilePaths    = $null
        ProfilesSourced = @()
    }
    # A remote session's profiles are files on the other machine; the attached runspace is on this one.
    if (-not $script:ComputerName) {
        $published.ProfilePaths = [ordered]@{
            AllUsersAllHosts       = $PROFILE.AllUsersAllHosts
            AllUsersCurrentHost    = $PROFILE.AllUsersCurrentHost
            CurrentUserAllHosts    = $PROFILE.CurrentUserAllHosts
            CurrentUserCurrentHost = $PROFILE.CurrentUserCurrentHost
        }
        $published.ProfilesSourced = @($ProfilesSourced)
    }
    [AppDomain]::CurrentDomain.SetData($script:AttachDataName, $published)
    Write-Diag 'Session runspace published for Enter-ClaudePwshSession.'
}

function Add-TerminalActivity {
    # Tells each terminal that waits for an answer what the agent is running, once the agent has read its
    # message: a wait with nothing on screen cannot be told from an agent that never saw the message.
    # Only Pwsh calls are visible from here; what the agent does with its other tools is not.
    [CmdletBinding()]
    param($Arguments)

    if ($script:MessagesAwaitingAnswer.IsEmpty) { return }
    $activity = if (-not [string]::IsNullOrWhiteSpace([string]$Arguments.code)) { Get-CodeSummary -Code ([string]$Arguments.code) }
                elseif ($Arguments.file) { "run $($Arguments.file)" }
    # The agent's own messages to the terminal are shown by what they deliver, not as activity.
    if (-not $activity -or $activity -match '^Send-TerminalMessage\b') { return }
    foreach ($waiting in @($script:MessagesAwaitingAnswer.Values)) {
        # A terminal that took a job is not watching; its entry has an Outbox instead.
        if ($waiting.Read -and -not $waiting.Outbox) { $waiting.Progress.Enqueue("running: $activity") }
    }
}

function Get-AgentWorkingMarkerPath {
    # Beside the server's record: the file exists while the agent of that server works.
    param([int]$ProcessId = $PID)
    Join-Path (Get-PwshSessionRecordDirectory) "$ProcessId.working"
}

function Set-AgentWorking {
    param([Parameter(Mandatory, Position = 0)][bool]$Working)
    if ($Working -eq $script:AgentWorking) { return }
    $script:AgentWorking = $Working
    $marker = Get-AgentWorkingMarkerPath
    if ($Working) { $null = New-Item -ItemType File -Path $marker -Force } else { Remove-Item -LiteralPath $marker -Force -ErrorAction Ignore }
}

function Wait-TerminalMessage {
    # The Listen tool's wait: until an attached terminal sends a message, the client sends anything
    # (a cancellation when the user interrupts, or another call), or $script:ListenSeconds pass.
    # Outside the gate, so the terminal can run commands in the session while the agent listens.
    [CmdletBinding()]
    param()

    $script:ListenMode = $true
    Set-AgentWorking $false
    $waited = [System.Diagnostics.Stopwatch]::StartNew()
    while ($script:TerminalInbox.IsEmpty -and $script:RequestInbox.Count -eq 0 -and $waited.Elapsed.TotalSeconds -lt $script:ListenSeconds) {
        # Each terminal is greeted once, when the agent is in fact listening: it may attach after the
        # first Listen call, so this is checked on every pass.
        foreach ($terminal in $script:AttachedTerminals.Values) {
            if ($terminal.Greeted) { continue }
            $terminal.Greeted = $true
            $terminal.Outbox.Enqueue('Hello, ready for work. I am listening: hey <message>')
        }
        # 200 ms: short enough that a message is answered without a visible delay.
        Start-Sleep -Milliseconds 200
    }
    Set-AgentWorking $true
}

function Invoke-GatedToolsCall {
    # A tools/call waits here while an attached terminal runs a command in the session: a runspace runs
    # one pipeline at a time, and a call started into a busy one fails with an error that says nothing
    # useful. Reset is let through, because it is how the agent takes the session back from a terminal
    # whose command hangs: closing the runspace ends that command, which releases the gate.
    [CmdletBinding()]
    param($Id, [Parameter(Mandatory)]$Params)

    if ([string]$Params.name -eq 'Reset') {
        Invoke-ToolsCall -Id $Id -Params $Params
        return
    }

    if ([string]$Params.name -eq 'Listen') { Wait-TerminalMessage }

    # The call's own timeout, so a call never waits longer for the session than it may run in it.
    # 10 s is Exec's default (Tools\Invoke-Tool.ps1); 600 s is its maximum.
    $waitSeconds = 10
    if ($null -ne $Params.arguments.timeoutSeconds) {
        $waitSeconds = [math]::Min([math]::Max([int]$Params.arguments.timeoutSeconds, 1), 600)
    }
    if (-not $script:SessionGate.Wait([timespan]::FromSeconds($waitSeconds))) {
        Write-Diag -Level WARN "Tool call waited ${waitSeconds}s behind an attached terminal; answered BUSY."
        Send-Result -Id $Id -Result @{
            content = @(@{ type = 'text'; text = "BUSY: a terminal attached with Enter-ClaudePwshSession has been running a command in the session for over ${waitSeconds}s. Retry later; Reset ends its command." })
            isError = $true
        }
        return
    }
    try {
        if ([string]$Params.name -eq 'Exec') { Add-TerminalActivity -Arguments $Params.arguments }
        Invoke-ToolsCall -Id $Id -Params $Params
    } finally { $null = $script:SessionGate.Release() }
}
