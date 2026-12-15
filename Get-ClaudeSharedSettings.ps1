function Get-ClaudeSharedSettings {
    <#
    .SYNOPSIS
        Returns the path of the shared settings.json in the personal directives
        tree, or nothing when there is none.

    .DESCRIPTION
        The file is settings.json in the directory $env:CLAUDE_USER_MD names (or
        the directory of the CLAUDE.md it names). Invoke-Claude passes it to
        claude with --settings, which layers it above ~/.claude/settings.json:
        its single values win, its permission and hook lists are added to the
        user file's, and the user file keeps whatever Claude Code writes itself.
    #>
    [CmdletBinding()]
    param()

    if (-not $env:CLAUDE_USER_MD) { return }
    try {
        $resolved = Invoke-Expression "`"$env:CLAUDE_USER_MD`""
    } catch {
        Write-Verbose "CLAUDE_USER_MD did not evaluate: $_"
        return
    }
    if (-not $resolved -or -not (Test-Path -LiteralPath $resolved)) { return }

    $root = if (Test-Path -LiteralPath $resolved -PathType Leaf) { Split-Path -Parent $resolved } else { $resolved }
    $path = Join-Path $root 'settings.json'
    if (Test-Path -LiteralPath $path -PathType Leaf) { $path }
}
