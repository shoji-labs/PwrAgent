<#
.SYNOPSIS
    MCP server, implemented entirely in PowerShell, that executes tool calls
    inside ONE long-lived pwsh runspace so session state persists.

.DESCRIPTION
    Claude Code's built-in PowerShell tool spawns a fresh process per call, so
    variables, functions, imported modules and environment changes are lost
    between commands. Anything expensive to establish - Enter-VsShell, a
    loaded module, a populated variable - has to be redone on every single
    call, or cannot be used at all.

    This server keeps a single runspace open for the lifetime of the process
    and runs every tool call in it. State therefore persists exactly as it does
    for a human at a prompt.

    A second benefit: output is rendered through the real PowerShell formatting
    engine inside the runspace, so object-returning cmdlets display as tables
    without the caller having to pipe through Out-String.

    STATE IS SHARED, SO IT CAN ALSO BE POISONED. A persistent session keeps
    whatever a command left behind, including preference variables. A manifest's
    ScriptsToProcess runs in the session's global scope, so importing a module
    that sets '$ErrorActionPreference = "Stop"' there changes error behaviour
    for every later call - PwrSearch does this through build.ps1. State
    reports the current preference, and Reset gives a clean session.

    TRANSPORT CONTRACT - stdio, newline-delimited JSON-RPC 2.0.
    stdout carries protocol frames and NOTHING else. Any stray pipeline output
    corrupts the stream and the client drops the connection. Diagnostics must
    therefore go through Write-Diag, which writes straight to stderr: pwsh's
    -File host renders the verbose and warning streams on STDOUT, so the usual
    Write-* cmdlets break the protocol as soon as anyone passes -Verbose.

.PARAMETER NoProfile
    Skip dot-sourcing profiles into the session runspace.

.PARAMETER ProfilePath
    Single profile to dot-source instead of the default chain. By default the
    runspace sources pwsh's whole $PROFILE chain in pwsh's order, so the
    session gets the same environment an interactive shell gets.

.EXAMPLE
    Start-PwshSessionMcpServer -Verbose

.EXAMPLE
    Register-PwshSessionMcp   # registers it as 'Pwsh' at user scope
#>
function Receive-AttachRequest {
    # An agent that hands its MCP servers a filtered environment (Codex does) drops
    # PWRAGENT_ATTACH_ID, so Invoke-Agent also leaves the id in a file named for the pid of the
    # shell that launched the agent. That shell is an ancestor of this server; its file is claimed.
    $requests = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'PwrAgent' 'attach'
    if (-not (Test-Path -LiteralPath $requests)) { return }
    $ancestor = (Get-Process -Id $PID).Parent
    # 8 levels: the agent, its shims and the launching shell are a few processes up at most.
    for ($level = 0; $level -lt 8 -and $ancestor; $level++) {
        $request = Join-Path $requests "$($ancestor.Id).id"
        if (Test-Path -LiteralPath $request) {
            $attachId = (Get-Content -LiteralPath $request -Raw).Trim()
            Remove-Item -LiteralPath $request -Force
            return $attachId
        }
        $ancestor = $ancestor.Parent
    }
}

function Start-PwshSessionMcpServer {
    [CmdletBinding(HelpUri = 'https://shoji-labs.github.io/docs/pwragent/start-pwshsessionmcpserver')]
    param(
        [switch]$NoProfile,
        [string]$ProfilePath,

        # Persisting the session costs a serialization pass, so it is debounced
        # rather than done on every call. Whichever threshold trips first wins.
        [int]$AutoSaveEveryCalls = 10,
        [int]$AutoSaveEverySeconds = 300,

        # Opt out entirely. The session then dies with the process, as it did
        # before 3.3.
        [switch]$NoAutoSave,

        # Start cold even when this session's own save file is present.
        [switch]$NoAutoRestore,

        # Exec output longer than this many characters is parked in a session variable ($PwrOutN) and only
        # its first -ParkHeadChars characters are returned. 0 turns parking off. Per call: Exec full=true.
        [int]$ParkOutputOverChars = 2000,
        [int]$ParkHeadChars = 800,

        # Run the session on another machine over ssh (pwsh SSH remoting; the machine's sshd needs a
        # 'Subsystem powershell' line). ComputerName may be a ~/.ssh/config alias; with -Port 0 the
        # port, user and key then come from that entry. -ProfilePath names a path on that machine.
        # Persistence is off for a remote session: the save file and Save-Context live with the local
        # client, not on the remote machine.
        [string]$ComputerName,
        [int]$Port,
        [string]$UserName,
        [string]$KeyFilePath,
        [string]$Subsystem = 'powershell',
        [int]$ConnectingTimeoutSeconds = 30
    )

    begin {
        $script:ServerName    = 'Pwsh'
        $script:ServerVersion = '1.0.0'
        $script:Runspace      = $null
        $script:StartedUtc    = [datetime]::UtcNow
        $script:CallCount     = 0

        # The parts in McpServer\ read their settings from script scope, not from this function's parameters.
        $script:NoProfile            = [bool]$NoProfile
        $script:ProfilePath          = $ProfilePath
        $script:AutoSaveEveryCalls   = $AutoSaveEveryCalls
        $script:AutoSaveEverySeconds = $AutoSaveEverySeconds
        $script:ParkOverChars        = $ParkOutputOverChars
        $script:ParkHeadChars        = $ParkHeadChars
        $script:ParkCount            = 0
        $script:JobsStarted          = 0

        $script:NoAutoSave      = [bool]$NoAutoSave -or [bool]$ComputerName
        $script:NoAutoRestore   = [bool]$NoAutoRestore -or [bool]$ComputerName

        $script:ComputerName            = $ComputerName
        $script:Port                    = $Port
        $script:UserName                = $UserName
        $script:KeyFilePath             = $KeyFilePath
        $script:Subsystem               = $Subsystem
        $script:ConnectingTimeoutSeconds = $ConnectingTimeoutSeconds
        $script:SessionNotice           = $null
        $script:LastSaveAt      = [datetime]::UtcNow
        $script:CallsAtLastSave = 0
        # Set when a resume recovered something, and cleared once reported: the
        # agent needs to be told its own earlier work is addressable, or it will
        # cheerfully recompute all of it.
        $script:ResumeNotice    = $null

        # Shared with terminals attached through Enter-ClaudePwshSession (McpServer\Attach.ps1): the gate
        # both sides hold while they run in the session, what a terminal sent with Start-Thinking,
        # and the terminals Send-TerminalMessage writes to.
        $script:SessionGate       = [System.Threading.SemaphoreSlim]::new(1, 1)
        # Set by 'claude -AttachTerminal' so the terminal it opens can find this server. Taken out of
        # the environment, or a claude started from this session would pass the same id on.
        $script:AttachId = $env:PWRAGENT_ATTACH_ID
        [Environment]::SetEnvironmentVariable('PWRAGENT_ATTACH_ID', $null)
        if (-not $script:AttachId) { $script:AttachId = Receive-AttachRequest }
        $script:TerminalInbox     = [System.Collections.Concurrent.ConcurrentQueue[object]]::new()
        $script:AttachedTerminals = [System.Collections.Concurrent.ConcurrentDictionary[guid, object]]::new()
        # Each message a terminal sends is numbered, and waits here for Send-TerminalMessage -ReplyTo.
        $script:MessagesAwaitingAnswer = [System.Collections.Concurrent.ConcurrentDictionary[int, object]]::new()
        $script:TerminalMessageNumber  = @{ Last = 0 }
        # Whether the agent works or waits, for an attached terminal to mirror as its tab's progress
        # indicator (Enter-ClaudePwshSession): a marker file that exists while it works (Set-AgentWorking).
        $script:AgentWorking = $false
        # True once the agent has called Listen: from then on it works whenever it is not listening.
        $script:ListenMode = $false

        # stdout must be UTF-8 with no BOM; a BOM would prefix the first frame
        # and make it unparseable.
        [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)

        # Frames go to the original stdout through a writer of their own, and Console.Out is pointed
        # elsewhere. pwsh's SSH transport writes ssh's error text ("Could not resolve hostname ...") to
        # Console.Out, which the client would read as a corrupt frame. A remote server collects that text
        # so a failed connection can report why; a local one sends strays to stderr.
        $script:FrameWriter = [System.IO.StreamWriter]::new([Console]::OpenStandardOutput(), [System.Text.UTF8Encoding]::new($false))
        $script:FrameWriter.AutoFlush = $true
        # Frames are written under this lock: the watchdog writes from its own thread.
        $script:FrameLock = [object]::new()
        $script:StrayOut = [System.IO.StringWriter]::new()
        [Console]::SetOut($(if ($ComputerName) { $script:StrayOut } else { [Console]::Error }))
    }

    process {
        Write-Diag "Starting $script:ServerName v$script:ServerVersion (pid $PID)."
        Write-PwshSessionRecord
        # A remote session connects on the first tool call, so a machine that is down answers that call
        # with the error instead of leaving initialize unanswered.
        if (-not $script:ComputerName) { Initialize-SessionRunspace }

        # Stdin is read on its own thread, and a watchdog answers queued calls that wait past their timeout
        # behind a busy one (McpServer\Watchdog.ps1). The loop below takes lines from the inbox in order.
        $shared = New-RequestShare
        # Script scope: Wait-TerminalMessage ends its wait when a frame arrives here.
        $script:RequestInbox = [System.Collections.Concurrent.BlockingCollection[object]]::new()
        Start-RequestReader -Shared $shared -Inbox $script:RequestInbox -RequestInput (Open-RequestInput) -Diag ${function:Write-Diag}
        Start-BusyWatchdog -Shared $shared -FrameWriter $script:FrameWriter -FrameLock $script:FrameLock -Diag ${function:Write-Diag}

        foreach ($queued in $script:RequestInbox.GetConsumingEnumerable()) {
            $line = $queued
            $dequeued = $null
            $null = $shared.Pending.TryDequeue([ref]$dequeued)
            if ($null -eq $line) {
                Write-Diag 'stdin closed; shutting down.'
                break
            }
            if ([string]::IsNullOrWhiteSpace($line)) { continue }

            try {
                $msg = $line | ConvertFrom-Json -AsHashtable
            } catch {
                Write-Diag -Level WARN "Unparseable frame discarded: $($_.Exception.Message)"
                continue
            }

            $method = [string]$msg.method
            $id     = $msg.id
            # A request has an id; a notification does not and must not be answered.
            $isNotification = -not $msg.ContainsKey('id')
            # The watchdog already answered this request as busy; it was never run.
            if (-not $isNotification -and $shared.Answered.ContainsKey([string]$id)) { continue }
            Write-Diag "<- $method$(if ($isNotification) { ' (notification)' })"

            switch -Regex ($method) {
                '^initialize$' {
                    # Echo the client's protocol version so we don't force a downgrade.
                    $clientVersion = [string]$msg.params.protocolVersion
                    if ([string]::IsNullOrWhiteSpace($clientVersion)) { $clientVersion = '2025-06-18' }
                    Send-Result -Id $id -Result @{
                        protocolVersion = $clientVersion
                        capabilities    = @{ tools = @{} }
                        serverInfo      = @{ name = $script:ServerName; version = $script:ServerVersion }
                    }
                }

                '^tools/list$' {
                    Send-Result -Id $id -Result @{ tools = @(Get-ToolDefinition) }
                }

                '^tools/call$' {
                    $shared.Busy = @{ Id = [string]$id; Started = [datetime]::UtcNow }
                    if ([string]$msg.params.name -ne 'Listen') { Set-AgentWorking $true }
                    try { Invoke-GatedToolsCall -Id $id -Params $msg.params } finally {
                        $shared.Busy = $null
                        # Outside Listen mode all that is known is whether a call is running.
                        if (-not $script:ListenMode) { Set-AgentWorking $false }
                    }
                }


                '^ping$' { Send-Result -Id $id -Result @{} }

                '^notifications/' { Write-Diag "Ignoring notification $method." }

                default {
                    if (-not $isNotification) {
                        Send-Failure -Id $id -Code -32601 -Message "Method not found: $method"
                    } else {
                        Write-Diag "Ignoring unknown notification $method."
                    }
                }
            }
        }
    }

    end {
        # MCP has no shutdown request to answer. For stdio the client closes our
        # stdin and then escalates to signals, so the EOF detected above is the
        # only graceful notice we get - and this is the last moment the runspace
        # still holds the session. Flush before disposing it, and tolerate
        # failure: a save is not worth blocking shutdown over.
        if ($script:Runspace -and -not $script:NoAutoSave) {
            try { $null = Save-SessionContext -Final } catch {
                Write-Diag -Level WARN "Final context save failed: $($_.Exception.Message)"
            }
        }

        if ($script:Runspace) {
            try { $script:Runspace.Close(); $script:Runspace.Dispose() } catch {
                Write-Diag -Level WARN "Error disposing runspace on shutdown: $($_.Exception.Message)"
            }
        }
        if ($shared) { $shared.Stop = $true }
        Remove-PwshSessionRecord
        Write-Diag 'Server stopped.'
    }
}

# The server's parts live in McpServer\. Dot-sourced here, at load time, so they share this file's
# scope (module scope when loaded by PwrAgent.psm1, script scope when run through mcp-server.ps1).
$script:McpServerRoot = Join-Path $PSScriptRoot 'McpServer'
foreach ($mcpPart in 'Protocol', 'Resolve-ProfilesToSource', 'Invoke-InSession', 'Persistence', 'Remote', 'Initialize-SessionRunspace', 'Attach', 'Tools\Definitions', 'Tools\Invoke-Tool', 'Dispatch', 'Watchdog') {
    . (Join-Path $script:McpServerRoot "$mcpPart.ps1")
}
