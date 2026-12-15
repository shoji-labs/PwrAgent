function Confirm-SessionRunspace {
    # Opens the session runspace when it is not open: the first use of a remote server, or after the
    # connection dropped. A failure is thrown to the caller, who answers the request with it.
    [CmdletBinding()]
    param()

    if ($script:Runspace -and $script:Runspace.RunspaceStateInfo.State -eq 'Opened') { return }
    if ($script:Runspace) {
        Write-Diag -Level WARN 'Runspace was not open; recreating it.'
        if ($script:ComputerName) {
            $script:SessionNotice = "connection to $script:ComputerName was lost and re-established; variables and modules from before are gone"
        }
        try { $script:Runspace.Dispose() } catch { Write-Diag "Disposing the broken runspace: $($_.Exception.Message)" }
    }
    $script:Runspace = $null
    Initialize-SessionRunspace
}

function Stop-CallChildProcess {
    # Kills the native processes a timed-out call started: every descendant of this server process created
    # since the call began. PowerShell.Stop() cannot interrupt a native command, and blocks until it exits,
    # so without this a hung git or ssh holds the session long past the timeout.
    param([Parameter(Mandatory)][datetime]$Since)

    $all = @(Get-CimInstance Win32_Process -Property ProcessId, ParentProcessId, CreationDate, Name)
    # CIM ids are UInt32 and $PID is Int32; hashtable keys of different types never match, so both are cast.
    $children = @{}
    foreach ($process in $all) {
        $key = [int]$process.ParentProcessId
        if (-not $children.ContainsKey($key)) { $children[$key] = [System.Collections.Generic.List[object]]::new() }
        $children[$key].Add($process)
    }
    $pending = [System.Collections.Generic.Queue[int]]::new()
    $pending.Enqueue($PID)
    while ($pending.Count) {
        $parent = $pending.Dequeue()
        foreach ($child in @($children[$parent])) {
            if (-not $child) { continue }
            $pending.Enqueue([int]$child.ProcessId)
            if ($child.CreationDate -ge $Since) {
                Write-Diag -Level WARN "Killing $($child.Name) ($($child.ProcessId)) left by a timed-out call."
                Stop-Process -Id $child.ProcessId -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

function Invoke-InSession {
    <#
        Runs $Code in the persistent runspace and returns the rendered
        text plus an error flag. Output is piped through Out-String
        INSIDE the runspace so the formatting engine produces the same
        tables a user would see.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Code,
        [int]$TimeoutSeconds = 10,

        # When the client asked for progress, every line produced is
        # reported as it appears. Null means nobody is listening.
        $ProgressToken,

        # Server plumbing - setting a preference, sourcing the profile,
        # the state probe. Runs the code as given: no wrapper, and no
        # context entry, because the log is a record of what the agent
        # was asked to run, not of how the session was built.
        [switch]$Internal
    )

    Confirm-SessionRunspace

    $ps = [powershell]::Create()
    $ps.Runspace = $script:Runspace
    try {
        # The code is wrapped, not replaced:
        #
        #   . { }            dot-sourced, NOT & { }, so an assignment in
        #                    the caller's code still lands in the
        #                    session scope and survives the call.
        #   ForEach-Object   tees the live objects into an accumulator
        #                    on the way past, so the context log keeps
        #                    real objects rather than rendered strings.
        #   Out-String -Stream
        #                    renders line by line as output is produced;
        #                    without -Stream there is nothing to report
        #                    until the command has already finished.
        #
        # The command text is passed through a session variable rather
        # than interpolated, so no quoting of the caller's code is
        # needed anywhere.
        if ($Internal) {
            $null = $ps.AddScript($Code)
            $null = $ps.AddCommand('Out-String').AddParameter('Stream', $true).AddParameter('Width', 200)
        } else {
            $script:Runspace.SessionStateProxy.SetVariable('__pwrAgentCommand', $Code)

            $wrapped = @"
`$global:__pwrAgentAccumulator = [System.Collections.Generic.List[object]]::new()
. { $Code } | ForEach-Object { `$null = `$global:__pwrAgentAccumulator.Add(`$_); `$_ } |
    Out-String -Stream -Width 200
Add-PwrAgentContextEntry -Command `$__pwrAgentCommand -Output `$global:__pwrAgentAccumulator
"@
            $null = $ps.AddScript($wrapped)
        }

        $sink = [System.Management.Automation.PSDataCollection[psobject]]::new()
        $feed = [System.Management.Automation.PSDataCollection[psobject]]::new()
        $feed.Complete()
        $callStarted = [datetime]::Now
        $async = $ps.BeginInvoke($feed, $sink)

        $body = [System.Collections.Generic.List[string]]::new()
        $errors = [System.Collections.Generic.List[string]]::new()
        $warnings = [System.Collections.Generic.List[string]]::new()
        $step = 0
        $deadline = [datetime]::UtcNow.AddSeconds($TimeoutSeconds)
        $timedOut = $false

        # Drain every stream on a tick, then report. Polling from this
        # one thread keeps a single writer on stdout; DataAdded handlers
        # would fire on worker threads and interleave JSON-RPC frames.
        while ($true) {
            $finished = $async.AsyncWaitHandle.WaitOne(150)

            foreach ($item in $sink.ReadAll()) {
                $line = [string]$item
                $body.Add($line)
                $step++; Send-Progress -Token $ProgressToken -Progress $step -Message (Format-ProgressLine -Text $line)
            }
            foreach ($item in $ps.Streams.Error.ReadAll()) {
                $errors.Add([string]$item)
                $step++; Send-Progress -Token $ProgressToken -Progress $step -Message (Format-ProgressLine -Text "ERROR: $item")
            }
            foreach ($item in $ps.Streams.Warning.ReadAll()) {
                $warnings.Add([string]$item)
                $step++; Send-Progress -Token $ProgressToken -Progress $step -Message (Format-ProgressLine -Text "WARNING: $item")
            }
            # Write-Host inside the runspace lands here, not on our stdout.
            foreach ($item in $ps.Streams.Information.ReadAll()) {
                $body.Add([string]$item)
                $step++; Send-Progress -Token $ProgressToken -Progress $step -Message (Format-ProgressLine -Text "$item")
            }
            # Verbose and debug are reported live but kept out of the
            # result, which is what they were before this change.
            foreach ($item in $ps.Streams.Verbose.ReadAll()) {
                $step++; Send-Progress -Token $ProgressToken -Progress $step -Message (Format-ProgressLine -Text "VERBOSE: $item")
            }
            foreach ($item in $ps.Streams.Debug.ReadAll()) {
                $step++; Send-Progress -Token $ProgressToken -Progress $step -Message (Format-ProgressLine -Text "DEBUG: $item")
            }

            if ($finished) { break }
            if ([datetime]::UtcNow -gt $deadline) {
                Write-Diag -Level WARN "Tool call exceeded ${TimeoutSeconds}s; stopping it."
                # Native children first: Stop() waits for them, so a hung one would hold it forever.
                Stop-CallChildProcess -Since $callStarted
                $stopping = $ps.BeginStop($null, $null)
                if (-not $stopping.AsyncWaitHandle.WaitOne(3000)) { Write-Diag -Level WARN 'The call did not stop within 3 s of its timeout.' }
                $timedOut = $true
                break
            }
        }

        # Every character returned is paid for in tokens on every later turn, so the text is compacted:
        # trailing padding trimmed (tables pad to width 200), blank runs collapsed, each error or warning
        # cut to its first line and at most three of each kept.
        $sb = [System.Text.StringBuilder]::new()
        $blank = $true
        foreach ($line in $body) {
            $trimmed = $line.TrimEnd()
            if ($trimmed -eq '') { if ($blank) { continue }; $blank = $true } else { $blank = $false }
            $null = $sb.AppendLine($trimmed)
        }

        # A terminating error (throw) never reaches Streams.Error and
        # EndInvoke is never called, so it only shows up here.
        if (-not $timedOut -and $ps.InvocationStateInfo.State -eq 'Failed') {
            $reason = $ps.InvocationStateInfo.Reason
            $errors.Add($(if ($reason.ErrorRecord) { [string]$reason.ErrorRecord } else { $reason.GetBaseException().Message }))
        }

        $hadError = $errors.Count -gt 0
        foreach ($section in @(@{ Name = 'errors'; Items = $errors }, @{ Name = 'warnings'; Items = $warnings })) {
            if ($section.Items.Count -eq 0) { continue }
            $null = $sb.AppendLine("--- $($section.Name) ---")
            foreach ($item in $section.Items | Select-Object -First 3) {
                $first = (($item -split "`r?`n") | Where-Object { $_.Trim() } | Select-Object -First 1)
                if ($first.Length -gt 300) { $first = $first.Substring(0, 300) + ' ...' }
                $null = $sb.AppendLine($first)
            }
            if ($section.Items.Count -gt 3) { $null = $sb.AppendLine("(+$($section.Items.Count - 3) more)") }
        }
        if ($timedOut) {
            # Whatever it printed before being stopped is usually the point, so it is kept.
            $null = $sb.AppendLine("TIMEOUT ${TimeoutSeconds}s: stopped; output above is partial; state kept.")
            $hadError = $true
        }

        $text = $sb.ToString().TrimEnd()
        if ([string]::IsNullOrWhiteSpace($text)) { $text = '(no output)' }
        return [pscustomobject]@{ Text = $text; HadError = $hadError }
    } catch {
        # A terminating error arrives wrapped in the SDK's "Exception
        # calling EndInvoke" shell. Unwrap it so the agent sees the
        # actual PowerShell error, and include anything the error
        # stream already captured.
        $base = $_.Exception.GetBaseException()
        $sb = [System.Text.StringBuilder]::new()
        $null = $sb.AppendLine("ERROR: $($base.Message)")
        if ($ps.Streams.Error.Count -gt 0) {
            foreach ($e in $ps.Streams.Error) { $null = $sb.AppendLine([string]$e) }
        }
        return [pscustomobject]@{ Text = $sb.ToString(); HadError = $true }
    } finally {
        $ps.Dispose()
    }
}
