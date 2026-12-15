<#
    PreToolUse hook for the built-in PowerShell tool: always denied. Use mcp__Pwsh__Exec.

    Contract: stdout must be the hook JSON and nothing else, so every diagnostic goes to stderr.
#>

@{
    hookSpecificOutput = @{
        hookEventName            = 'PreToolUse'
        permissionDecision       = 'deny'
        permissionDecisionReason = 'The built-in PowerShell tool is denied. Use mcp__Pwsh__Exec.'
    }
} | ConvertTo-Json -Depth 5 -Compress
exit 0
