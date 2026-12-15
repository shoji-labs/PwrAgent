function Save-SessionContext {
    <#
        Persist the session by calling Save-Context INSIDE the runspace -
        the only place the context log and the agent's variables exist.

        Called on a debounce during tool calls and once more at shutdown.
        The debounce is the part that matters: a save that only happens on
        the way out is lost to a SIGKILL, a crash or a power cut, and MCP
        has no shutdown handshake to lean on - for stdio the client simply
        closes stdin and then escalates to signals.
    #>
    [CmdletBinding()]
    param([switch]$Final)

    if ($script:NoAutoSave) { return $null }

    $res = Invoke-InSession -Internal -TimeoutSeconds 120 -Code @'
$__pwrAgentSave = Save-Context -ErrorAction SilentlyContinue
if ($__pwrAgentSave) { "$($__pwrAgentSave.Entries) entries, $($__pwrAgentSave.VariablesSaved) variables -> $($__pwrAgentSave.Path.FullName)" }
'@
    $script:LastSaveAt    = [datetime]::UtcNow
    $script:CallsAtLastSave = $script:CallCount
    $summary = ([string]$res.Text).Trim()
    if ($summary -eq '(no output)') { $summary = '' }
    if ($res.HadError -or -not $summary) {
        Write-Diag -Level WARN "Context autosave produced nothing$(if ($Final) { ' at shutdown' }). $($res.Text)"
        return $null
    }
    Write-Diag "Context saved$(if ($Final) { ' at shutdown' }): $summary"
    return $summary
}
