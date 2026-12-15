<#
    Entry point for the Pwsh MCP server. Spawned by the MCP client:

        pwsh -NoLogo -NoProfile -File <this file>

    -NoProfile applies to THIS process only. The session runspace the server
    hands to tool calls sources the profile itself, so the agent still gets the
    full environment.

    Keep this file free of pipeline output: stdout belongs to JSON-RPC.
#>
[CmdletBinding()]
param(
    [switch]$NoProfile,
    [string]$ProfilePath,

    # Passed through so the registered args can tune persistence without
    # editing the server: an entry in .claude.json is the only place a user
    # gets to set these.
    [int]$AutoSaveEveryCalls = 10,
    [int]$AutoSaveEverySeconds = 300,
    [switch]$NoAutoSave,
    [switch]$NoAutoRestore,

    # Long Exec output is parked in a session variable; see Start-PwshSessionMcpServer.
    [int]$ParkOutputOverChars = 2000,
    [int]$ParkHeadChars = 800,

    # Run the session on another machine over ssh; see Start-PwshSessionMcpServer.
    [string]$ComputerName,
    [int]$Port,
    [string]$UserName,
    [string]$KeyFilePath,
    [string]$Subsystem = 'powershell',
    [int]$ConnectingTimeoutSeconds = 30
)

. (Join-Path $PSScriptRoot 'Start-PwshSessionMcpServer.ps1')

Start-PwshSessionMcpServer -NoProfile:$NoProfile -ProfilePath $ProfilePath `
    -AutoSaveEveryCalls $AutoSaveEveryCalls -AutoSaveEverySeconds $AutoSaveEverySeconds `
    -NoAutoSave:$NoAutoSave -NoAutoRestore:$NoAutoRestore `
    -ParkOutputOverChars $ParkOutputOverChars -ParkHeadChars $ParkHeadChars `
    -ComputerName $ComputerName -Port $Port -UserName $UserName -KeyFilePath $KeyFilePath `
    -Subsystem $Subsystem -ConnectingTimeoutSeconds $ConnectingTimeoutSeconds
