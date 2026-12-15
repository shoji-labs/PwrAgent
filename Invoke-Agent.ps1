<#
.SYNOPSIS
    Launches a console coding agent with the PowerShell session, directives and profiles
    PwrAgent gives Claude Code.
.DESCRIPTION
    The alias it is called by picks the agent: codex, copilot, qwen, opencode, agy and grok each
    reach it through a launcher that passes -Agent (claude has its own, Invoke-Claude).
    Arguments the launcher does not know are passed to the agent unchanged.
.EXAMPLE
    codex
.EXAMPLE
    qwen -P review 'explain this repo'
.EXAMPLE
    codex -Happier
#>
[CmdletBinding(PositionalBinding = $false)]
param(
    # Which agent, when called as Invoke-Agent rather than through an agent alias.
    [string]$Agent,
    # A named profile from an agent-profiles directory whose "agent" is this agent.
    [Alias('P', 'Profile')]
    [string]$AgentProfile,
    [switch]$ListProfiles,
    # Host the agent in Happier, so the session can be continued from the Happier app.
    [switch]$Happier,
    # Split the window and open a terminal in the agent's Pwsh session, which the agent listens to.
    [switch]$AttachTerminal,
    # Full path of the agent executable to launch instead of the one found on PATH.
    [string]$Executable,
    [Parameter(ValueFromRemainingArguments)]
    [string[]]$AgentArgs = @()
)

. (Join-Path $PSScriptRoot 'AgentCatalog.ps1')
. (Join-Path $PSScriptRoot 'AgentSetup.ps1')
. (Join-Path $PSScriptRoot 'ClaudeProfiles.ps1')
. (Join-Path $PSScriptRoot 'Get-AgentCoreDirective.ps1')
. (Join-Path $PSScriptRoot 'Sync-ClaudeSkills.ps1')
. (Join-Path $PSScriptRoot 'Start-AttachedTerminal.ps1')

if (-not $Agent) { throw 'Name the agent with -Agent, or call it by its alias (codex, copilot, ...).' }
$definition = Get-AgentDefinition -Name $Agent

if ($ListProfiles) { return Show-ClaudeProfile -Agent $Agent }

$envDelta = [ordered]@{}
if ($AgentProfile) {
    $selected = Resolve-ClaudeProfile -Name $AgentProfile -Agent $Agent
    Write-Verbose "PwrAgent profile: $($selected.Name)"
    foreach ($entry in $selected.env.PSObject.Properties) { $envDelta[$entry.Name] = [string]$entry.Value }
    if ($selected.executable -and -not $Executable) { $Executable = [string]$selected.executable }
    if ($selected.happier -and -not $PSBoundParameters.ContainsKey('Happier')) { $Happier = [switch]::Present }
    # Profile arguments first, so what the caller typed comes later and wins.
    if ($selected.args) { $AgentArgs = @($selected.args) + @($AgentArgs) }
}

$path = if ($Executable) { $Executable } else { Get-AgentExecutable -Name $definition.Executable }
if (-not $path) { throw "$($definition.Name) is not installed. Run: Install-Agent -Name $Agent" }

# The Pwsh MCP session is the agent's only shell: registered here, the built-in one taken away
# below, and AGENT-core.md tells it so.
Register-AgentMcp -Agent $definition
Set-AgentShellDenial -Agent $definition
Set-AgentMcpApproval -Agent $definition
Set-AgentDirective -Agent $definition
$null = Sync-ClaudeSkills -SkillsRoot (Join-Path $HOME ($definition.Skills -replace '/', [IO.Path]::DirectorySeparatorChar)) -Quiet

$command = $path
$commandArgs = @($definition.DenyShellArgs) + @($definition.McpAllowArgs) + @($AgentArgs)

# -AttachTerminal: the Pwsh MCP server the agent starts takes this id from its environment, or from
# the request file when the agent filters what its servers inherit, and the terminal opened below
# waits for the session that carries it. The opening prompt makes the agent listen to it.
$attachRequest = $null
if ($AttachTerminal) {
    $attachId = [guid]::NewGuid().ToString('n')
    $envDelta['PWRAGENT_ATTACH_ID'] = $attachId
    $requests = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'PwrAgent' 'attach'
    $null = New-Item -ItemType Directory $requests -Force
    $attachRequest = Join-Path $requests "$PID.id"
    Set-Content -LiteralPath $attachRequest -Value $attachId -NoNewline
    $listenPrompt = 'Call the Listen tool of the Pwsh MCP server now, before writing anything. A terminal is attached to your pwsh session, and the user types to you there: Listen waits for a message. Answer each message with the Reply tool of the same server (its number, your answer), do the work it asks for, then call Listen again. Keep doing this until the user tells you there to stop.'
    $promptArgs = if ($definition.PromptOption) { @($definition.PromptOption, $listenPrompt) } else { @($listenPrompt) }
    $commandArgs = $commandArgs + $promptArgs
    Start-AttachedTerminal -AttachId $attachId
}
if ($Happier) {
    if (-not $definition.Happier) { throw "Happier cannot host $($definition.Name)." }
    $command = Get-HappierExecutable
    if (-not $command) { throw 'Happier is not installed. Run: Install-Agent -Companions' }
    $commandArgs = @($definition.Happier) + $commandArgs
}

# The environment changes are for the agent only: applied around the call, then put back.
$saved = @{}
foreach ($name in $envDelta.Keys) {
    $saved[$name] = [Environment]::GetEnvironmentVariable($name)
    [Environment]::SetEnvironmentVariable($name, $envDelta[$name])
}
try {
    Write-Verbose "Launching $command $($commandArgs -join ' ')"
    & $command @commandArgs
} finally {
    foreach ($name in $saved.Keys) { [Environment]::SetEnvironmentVariable($name, $saved[$name]) }
    if ($attachRequest) { Remove-Item -LiteralPath $attachRequest -Force -ErrorAction Ignore }
}
