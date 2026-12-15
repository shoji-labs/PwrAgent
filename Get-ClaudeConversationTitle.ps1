function Get-ClaudeConversationTitle {
    <#
    .SYNOPSIS
        The title Claude Code shows for a conversation, read from its transcript.
    .DESCRIPTION
        A transcript is ~/.claude/projects/<project>/<session id>.jsonl. Claude Code appends a
        'custom-title' line when the user renames the conversation and an 'ai-title' line each time it
        generates one, so the last line of a kind is the current one, and the user's own wins.
    .OUTPUTS
        string, or nothing when the session has no transcript or no title yet.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$SessionId)

    if (-not $SessionId) { return }
    $configDirectory = $env:CLAUDE_CONFIG_DIR
    if (-not $configDirectory) { $configDirectory = Join-Path $HOME '.claude' }
    # One wildcard level: the project folder's name is derived from a working directory this cannot know.
    $transcript = Get-ChildItem -Path (Join-Path (Join-Path (Join-Path $configDirectory 'projects') '*') "$SessionId.jsonl") -File -ErrorAction Ignore |
        Select-Object -First 1
    if (-not $transcript) {
        Write-Verbose "No transcript for session $SessionId under $configDirectory."
        return
    }

    $titleLines = @(Select-String -LiteralPath $transcript.FullName -Pattern '^\{"type":"(custom-title|ai-title)"')
    $custom = $titleLines | Where-Object { $_.Matches[0].Groups[1].Value -eq 'custom-title' } | Select-Object -Last 1
    if ($custom) { return ($custom.Line | ConvertFrom-Json).customTitle }
    $generated = $titleLines | Select-Object -Last 1
    if ($generated) { return ($generated.Line | ConvertFrom-Json).aiTitle }
}
