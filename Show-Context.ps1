function Show-Context {
    <#
    .SYNOPSIS
        List entries in $global:PwrAgentContext so you can see what is already
        parked in the session before re-running a command.

    .DESCRIPTION
        Every MCP Pwsh Exec call pushes an entry into $global:PwrAgentContext
        with its command and the live object it produced. This cmdlet surfaces
        that log so an agent (or a human) can grep for a prior result instead
        of recomputing it - the raw object is still reachable through
        $global:PwrAgentContext[<Index>].Output.

        Returns objects of type PwrAgent.ContextEntry; the module's format
        file controls the table rendering.

    .PARAMETER Last
        Show the N most-recent entries. Default 20. Pass 0 for all.

    .PARAMETER Pattern
        Regex filter on the Command field.

    .EXAMPLE
        Show-Context

    .EXAMPLE
        Show-Context -Pattern 'git log' -Last 0

    .EXAMPLE
        $global:PwrAgentContext[(Show-Context -Last 5 | Where-Object OutputType -eq 'String')[0].Index].Output

    .LINK
        https://shoji-labs.github.io/docs/pwragent/show-context
    #>
    [CmdletBinding(HelpUri = 'https://shoji-labs.github.io/docs/pwragent/show-context')]
    param(
        # A [switch] parameter here collides with how the MCP wrapper pipes the
        # function's output through Out-String; the binder reports it as an
        # Object[]-to-SwitchParameter cast failure. The simpler shape - one int
        # with 0 meaning 'all' - sidesteps that entirely and keeps the two usage
        # modes distinguishable at the call site.
        [int]$Last = 20,

        [string]$Pattern
    )

    if (-not $global:PwrAgentContext -or $global:PwrAgentContext.Count -eq 0) {
        Write-Verbose '$global:PwrAgentContext is empty.'
        return
    }

    # Project every entry with a FULL-LIST negative index, so -1 always means
    # 'the latest call' regardless of filtering or slicing. The caller can hand
    # that index straight back to $global:PwrAgentContext.
    $all   = @($global:PwrAgentContext)
    $total = $all.Count
    $now   = [datetime]::UtcNow

    $proj = for ($i = 0; $i -lt $total; $i++) {
        $e   = $all[$i]
        $out = $e.Output

        $outType = if ($null -eq $out) { '(null)' } else { $out.GetType().Name }
        $outSize = if ($out -is [string]) {
            $out.Length
        } elseif ($out -is [System.Collections.ICollection]) {
            $out.Count
        } else {
            $null
        }

        [pscustomobject]@{
            PSTypeName = 'PwrAgent.ContextEntry'
            Index      = $i - $total
            Timestamp  = $e.Timestamp
            Age        = New-TimeSpan -Start $e.Timestamp -End $now
            Command    = $e.Command
            OutputType = $outType
            OutputSize = $outSize
        }
    }

    if ($Pattern) { $proj = $proj | Where-Object { $_.Command -match $Pattern } }
    if ($Last -gt 0) { $proj = $proj | Select-Object -Last $Last }
    $proj
}
