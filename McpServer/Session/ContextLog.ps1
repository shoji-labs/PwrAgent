function global:Add-PwrAgentContextEntry {
    [CmdletBinding()]
    param([string]$Command, $Output)

    if (-not $global:PwrAgentContext) {
        $global:PwrAgentContext = [System.Collections.Generic.List[pscustomobject]]::new()
    }
    $null = $global:PwrAgentContext.Add([pscustomobject]@{
        HistoryId = -1
        Timestamp = [datetime]::UtcNow
        Source    = 'Agent'
        Command   = $Command
        Output    = $Output
    })

    # Bounded on purpose: every entry pins the live objects it captured, so an
    # unbounded log would hold every result of a long session in memory. 500 is
    # chosen to outlast a long session's worth of calls; the cost is that a few
    # large results stay reachable far longer than they are interesting.
    while ($global:PwrAgentContext.Count -gt 500) {
        $global:PwrAgentContext.RemoveAt(0)
    }
}
