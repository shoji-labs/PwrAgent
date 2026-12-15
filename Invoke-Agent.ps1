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
Set-AgentDirective -Agent $definition
$null = Sync-ClaudeSkills -SkillsRoot (Join-Path $HOME ($definition.Skills -replace '/', [IO.Path]::DirectorySeparatorChar)) -Quiet

$command = $path
$commandArgs = @($definition.DenyShellArgs) + @($AgentArgs)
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
}
