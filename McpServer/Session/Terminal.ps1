function Send-TerminalMessage {
    <#
        The agent's side of the conversation Start-Thinking starts in a terminal attached with
        Enter-ClaudePwshSession. -ReplyTo <n> answers message #n: the text becomes the answer that
        terminal is waiting for. Without it, or when #n is no longer waiting, the line is queued for
        every attached terminal, which shows it above its next prompt. -ReplyTo <n> -Progress reports
        on the work for #n without answering it: the waiting terminal shows the line and keeps
        waiting. Returns what happened, so the agent knows whether anyone got it.
    #>
    param(
        [Parameter(Mandatory, Position = 0)][string]$Message,
        [int]$ReplyTo,
        [switch]$Progress
    )

    $attach = [AppDomain]::CurrentDomain.GetData('PwrAgent.PwshSession')
    if (-not $attach) { return 'No terminal is attached; the message was not delivered.' }

    if ($Progress) {
        $waiting = $null
        if (-not $ReplyTo -or -not $attach.AwaitingAnswer.TryGetValue($ReplyTo, [ref]$waiting)) { return "-Progress needs -ReplyTo with a message that is still waiting; nothing was shown." }
        # A terminal that took a job reads its Outbox at the next prompt; one that waits reads Progress now.
        if ($waiting.Outbox) { $waiting.Outbox.Enqueue("progress on #${ReplyTo}: $Message") } else { $waiting.Progress.Enqueue($Message) }
        return "Progress shown for #$ReplyTo."
    }

    $notWaiting = ''
    if ($ReplyTo) {
        $waiting = $null
        if ($attach.AwaitingAnswer.TryRemove($ReplyTo, [ref]$waiting)) {
            if ($waiting.Runspace.RunspaceStateInfo.State -ne 'Opened') { return "The terminal that sent #$ReplyTo has left; the answer was not delivered." }
            $null = $waiting.Answer.TrySetResult($Message)
            # Set when the terminal took a job instead of waiting: it is told at its next prompt.
            if ($waiting.Outbox) { $waiting.Outbox.Enqueue("answer to #${ReplyTo}: $Message") }
            return "Answered #$ReplyTo."
        }
        $notWaiting = "#$ReplyTo is not waiting for an answer. "
    }

    $queued = 0
    foreach ($terminal in @($attach.Terminals.Values)) {
        if ($terminal.Runspace.RunspaceStateInfo.State -ne 'Opened') {
            $gone = $null
            $null = $attach.Terminals.TryRemove($terminal.Runspace.InstanceId, [ref]$gone)
            continue
        }
        $terminal.Outbox.Enqueue($Message)
        $queued++
    }
    if ($queued -eq 0) { return "${notWaiting}No terminal is attached; the message was not delivered." }
    "${notWaiting}Queued for $queued attached terminal(s); shown above their next prompt."
}
