function Get-ClaudePwshSession {
    <#
    .SYNOPSIS
        Lists the running Pwsh MCP sessions on this machine, named after their conversations.
    .DESCRIPTION
        Each Claude Code session runs its own Pwsh MCP server, and each server leaves a record while it
        runs. A session is named with the title Claude Code shows for its conversation, or with its
        project folder until the conversation has one. Records of servers that are gone are removed.

        Pass a session to Enter-ClaudePwshSession by name to work inside it.
    .PARAMETER Name
        Only sessions whose name matches. Wildcards are allowed.
    .EXAMPLE
        Get-ClaudePwshSession
    .EXAMPLE
        Get-ClaudePwshSession *remoting*
    .OUTPUTS
        PwrAgent.PwshSession: Name, Project, Started, Id (the server's process id), SessionId, ComputerName,
        AttachId (set when the session was started by 'claude -AttachTerminal').

    .LINK
        https://shoji-labs.github.io/docs/pwragent/get-claudepwshsession
    #>
    [CmdletBinding(HelpUri = 'https://shoji-labs.github.io/docs/pwragent/get-claudepwshsession')]
    [OutputType('PwrAgent.PwshSession')]
    param([Parameter(Position = 0)][SupportsWildcards()][string]$Name = '*')

    $directory = Get-PwshSessionRecordDirectory
    if (-not (Test-Path -LiteralPath $directory)) { return }

    $sessions = foreach ($recordFile in Get-ChildItem -LiteralPath $directory -Filter *.json -File) {
        $record = Get-Content -LiteralPath $recordFile.FullName -Raw | ConvertFrom-Json
        $process = Get-Process -Id $record.ProcessId -ErrorAction Ignore
        # Within 2 s, not equal: Linux and macOS work a start time out from the boot time, and two reads
        # of the same process differ by a few milliseconds. A reused process id differs by far more.
        $startDrift = if ($process) { [math]::Abs($process.StartTime.ToUniversalTime().Ticks - $record.StartTimeTicks) }
        if (-not $process -or $startDrift -gt [timespan]::FromSeconds(2).Ticks) {
            Write-Verbose "Server $($record.ProcessId) is gone; removing its record."
            Remove-Item -LiteralPath $recordFile.FullName -Force
            continue
        }
        $title = Get-ClaudeConversationTitle -SessionId $record.SessionId
        if (-not $title) { $title = Split-Path $record.ProjectDirectory -Leaf }
        [pscustomobject]@{
            PSTypeName   = 'PwrAgent.PwshSession'
            Name         = $title
            Project      = $record.ProjectDirectory
            Started      = $process.StartTime
            Id           = [int]$record.ProcessId
            SessionId    = $record.SessionId
            ComputerName = $record.ComputerName
            AttachId     = $record.AttachId
        }
    }
    $sessions | Where-Object { $_.Name -like $Name } | Sort-Object Started
}
