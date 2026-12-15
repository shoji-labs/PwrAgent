<#
    SubagentStart hook: give every subagent the core directives.

    Subagents do not inherit --append-system-prompt, so a subagent starts without
    the rule that the shell is mcp__Pwsh__Exec, and falls back to the built-in
    PowerShell tool. This hook returns the same CLAUDE-core.md files the main
    session gets (Get-ClaudeCoreDirective) as additional context when the
    subagent starts, so the rules reach it the same way they reach the main
    session.

    FAILS OPEN. If a file cannot be read, the subagent starts without the
    context, as it did before, and the error goes to stderr.

    Contract: stdout must be the hook JSON and nothing else, so every diagnostic
    goes to stderr. Stdin is not read: the caller does not close the pipe, so
    reading it blocks the hook.
#>

try {
    . (Join-Path $PSScriptRoot '..' 'Get-ClaudeCoreDirective.ps1')
    $coreParts = foreach ($corePath in (Get-ClaudeCoreDirective)) {
        Get-Content -LiteralPath $corePath -Raw -ErrorAction Stop
    }
    $core = $coreParts -join "`n`n"
} catch {
    [Console]::Error.WriteLine("Add-PwshDirectiveToSubagent: could not read the core directives, starting the subagent without them. $($_.Exception.Message)")
    exit 0
}

@{
    hookSpecificOutput = @{
        hookEventName     = 'SubagentStart'
        additionalContext = $core
    }
} | ConvertTo-Json -Depth 5 -Compress

exit 0
