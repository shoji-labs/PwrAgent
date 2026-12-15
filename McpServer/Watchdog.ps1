# Request reader and busy watchdog.
#
# The server runs each tools/call inline on its one thread, so a request that arrives while another call is
# running waits in the pipe, and its own timeout never starts. The agent then waits with no reply.
#
# A reader drains stdin as lines arrive. A watchdog answers any queued tools/call that has waited past its
# timeout while another call is still running, so the agent gets a prompt error instead. The main loop skips
# such a request when its turn comes. Both run on one runspace pool, sized to CPUs x 4.

function New-RequestShare {
    # State shared by the main loop, the reader and the watchdog. Synchronized, because all three touch it.
    $pool = [runspacefactory]::CreateRunspacePool(1, [Environment]::ProcessorCount * 4)
    $pool.Open()
    [hashtable]::Synchronized(@{
        Pool     = $pool
        Busy     = $null
        Stop     = $false
        Pending  = [System.Collections.Concurrent.ConcurrentQueue[object]]::new()
        Answered = [hashtable]::Synchronized(@{})
    })
}

function Start-RequestReader {
    # Reads stdin on a pool runspace into the inbox, in arrival order. Each line is also queued in
    # Shared.Pending with its arrival time and request details, so the main loop dequeues in step.
    # A null line marks end of input.
    param([Parameter(Mandatory)]$Shared, [Parameter(Mandatory)]$Inbox, [Parameter(Mandatory)][System.IO.TextReader]$RequestInput, [Parameter(Mandatory)]$Diag)

    $ps = [powershell]::Create()
    $ps.RunspacePool = $Shared.Pool
    $null = $ps.AddScript({
        param($Shared, $Inbox, $RequestInput)
        while ($true) {
            $line = $RequestInput.ReadLine()
            $request = $null
            if ($null -ne $line) {
                try {
                    $msg = $line | ConvertFrom-Json -AsHashtable
                    $timeout = 10
                    if ($msg.params.arguments.timeoutSeconds) { $timeout = [int]$msg.params.arguments.timeoutSeconds }
                    if ($msg.ContainsKey('id')) {
                        $request = @{ Id = [string]$msg.id; Method = [string]$msg.method; Timeout = $timeout }
                    }
                } catch { }
            }
            $Shared.Pending.Enqueue([pscustomobject]@{ Request = $request; At = [datetime]::UtcNow })
            $Inbox.Add($line)
            if ($null -eq $line) { break }
        }
    }).AddArgument($Shared).AddArgument($Inbox).AddArgument($RequestInput)
    $async = $ps.BeginInvoke()
    Start-Sleep -Milliseconds 300
    if ($async.IsCompleted) { & $Diag -Message "request reader exited: $($ps.Streams.Error | Out-String)" -Level WARN }
}

function Start-BusyWatchdog {
    # Answers queued tools/call requests that have waited past their timeout while another call is busy.
    # Writes through the shared frame writer under the frame lock, so it never interleaves with a result.
    param([Parameter(Mandatory)]$Shared, [Parameter(Mandatory)]$FrameWriter, [Parameter(Mandatory)]$FrameLock, [Parameter(Mandatory)]$Diag)

    $ps = [powershell]::Create()
    $ps.RunspacePool = $Shared.Pool
    $null = $ps.AddScript({
        param($Shared, $FrameWriter, $FrameLock, $Diag)
        while (-not $Shared.Stop) {
            Start-Sleep -Milliseconds 500
            $busy = $Shared.Busy
            if (-not $busy) { continue }
            $now = [datetime]::UtcNow
            foreach ($entry in $Shared.Pending.ToArray()) {
                $request = $entry.Request
                if ($null -eq $request -or $request.Method -ne 'tools/call') { continue }
                if ($request.Id -eq $busy.Id -or $Shared.Answered.ContainsKey($request.Id)) { continue }
                $waited = ($now - $entry.At).TotalSeconds
                if ($waited -lt $request.Timeout) { continue }

                $Shared.Answered[$request.Id] = $true
                $ranFor = [int]($now - $busy.Started).TotalSeconds
                $text = "BUSY: call $($busy.Id) has run ${ranFor}s; this call was not run. Subagent: report STUCK, do not Reset."
                $frame = @{ jsonrpc = '2.0'; id = $request.Id; result = @{ content = @(@{ type = 'text'; text = $text }); isError = $true } } |
                    ConvertTo-Json -Depth 24 -Compress
                [System.Threading.Monitor]::Enter($FrameLock)
                try { $FrameWriter.WriteLine($frame) } finally { [System.Threading.Monitor]::Exit($FrameLock) }
            }
        }
    }).AddArgument($Shared).AddArgument($FrameWriter).AddArgument($FrameLock).AddArgument($Diag)
    $async = $ps.BeginInvoke()
    # A pool script that throws ends with no sign anywhere else, so report it through Write-Diag, passed in
    # because a pool runspace does not have the server's functions.
    Start-Sleep -Milliseconds 300
    if ($async.IsCompleted) { & $Diag -Message "busy watchdog exited: $($ps.Streams.Error | Out-String)" -Level WARN }
}
