function Invoke-ToolsCall {
    # One tools/call request: announce it, run it, then shape what goes back (park long output, report
    # finished jobs, resume and save notices) and answer.
    [CmdletBinding()]
    param($Id, [Parameter(Mandatory)]$Params)

    $toolName = [string]$Params.name
    $toolArgs = $Params.arguments

    # Say what is about to run, before running it: an MCP call
    # otherwise renders as "Calling Pwsh..." with no visible
    # input, which leaves the user unable to see what the agent
    # is doing in their own shell.
    $progressToken = $Params._meta.progressToken
    if ($null -ne $progressToken -and $toolName -eq 'Exec') {
        $summary = if (-not [string]::IsNullOrWhiteSpace([string]$toolArgs.code)) { Get-CodeSummary -Code ([string]$toolArgs.code) }
                   elseif ($toolArgs.file) { "run $($toolArgs.file)" }
        if ($summary) { Send-Progress -Token $progressToken -Message $summary }
    }

    try {
        Confirm-SessionRunspace
        $res = Invoke-Tool -Name $toolName -Arguments $toolArgs -ProgressToken $progressToken
    } catch {
        # A connection that cannot be opened must reach the agent as a result, not leave the request unanswered.
        $res = [pscustomobject]@{ Text = "ERROR: $($_.Exception.GetBaseException().Message)"; HadError = $true }
    }
    $text = $res.Text

    # Long output is parked in a session variable and only the head is returned: a result is paid for in
    # tokens on every turn that follows it, and the full text is still one variable away. full=true opts out.
    if ($toolName -eq 'Exec' -and $script:ParkOverChars -gt 0 -and -not $toolArgs.full -and $text.Length -gt $script:ParkOverChars) {
        $script:ParkCount++
        $variable = "PwrOut$($script:ParkCount)"
        $script:Runspace.SessionStateProxy.SetVariable($variable, $text)
        $head = $text.Substring(0, [math]::Min($script:ParkHeadChars, $text.Length))
        $text = "$head`n" + ("... [{0} chars; rest in `${1}]" -f $res.Text.Length, $variable)
    }

    # Report a resume once, on the first result that goes back.
    if ($script:ResumeNotice) {
        $text = "$text`n[resumed: $($script:ResumeNotice)]"
        $script:ResumeNotice = $null
    }

    if ($script:SessionNotice) {
        $text = "$text`n[$($script:SessionNotice)]"
        $script:SessionNotice = $null
    }

    # What the user typed with Start-Thinking in an attached terminal. Nothing can interrupt the
    # agent, so it rides on the next result that goes back, like a finished job below: at once when
    # the agent waits in Listen.
    $terminalMessage = $null
    while ($script:TerminalInbox.TryDequeue([ref]$terminalMessage)) {
        $waiting = $null
        if (-not $script:MessagesAwaitingAnswer.TryGetValue($terminalMessage.Number, [ref]$waiting)) { continue }
        $text = "$text`n[from the attached terminal #$($terminalMessage.Number): $($terminalMessage.Text)]"
        # From here on the terminal that waits is told what the agent runs (Add-TerminalActivity).
        $waiting.Read = $true
        $waiting.Progress.Enqueue('the agent has your message')
    }

    # A finished background job is announced on the next call, since nothing can interrupt the agent.
    if ($script:JobsStarted -gt 0 -and $toolName -in 'Exec', 'State') {
        $done = Invoke-InSession -Internal -TimeoutSeconds 30 -Code 'Update-PwrAgentJobs'
        $note = ([string]$done.Text).Trim()
        if ($note -and $note -ne '(no output)') { $text = "$text`n[" + ($note -replace '\r?\n', '; ') + ']' }
    }

    # Debounced persistence. The footer is appended only on the
    # calls where a save actually happened, so it stays rare -
    # and it doubles as the breadcrumb that survives a context
    # compaction, which the agent would otherwise come out of
    # with no idea that a parked log exists. Compaction itself
    # destroys nothing: it is client-side, and this runspace
    # never hears about it.
    if (-not $script:NoAutoSave -and $toolName -eq 'Exec') {
        $dueByCalls = ($script:CallCount - $script:CallsAtLastSave) -ge $script:AutoSaveEveryCalls
        $dueByTime  = ([datetime]::UtcNow - $script:LastSaveAt).TotalSeconds -ge $script:AutoSaveEverySeconds
        if ($dueByCalls -or $dueByTime) {
            # The save itself is the point; the footer is only a breadcrumb for after a compaction,
            # so it is kept to a few tokens.
            $summary = Save-SessionContext
            if ($summary) {
                $text = "$text`n[saved]"
            }
        }
    }

    Send-Result -Id $Id -Result @{
        content = @(@{ type = 'text'; text = $text })
        isError = [bool]$res.HadError
    }
}
