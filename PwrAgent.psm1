set-alias Invoke-Claude $PSScriptRoot\Invoke-Claude.ps1 -scope global
Export-ModuleMember -Alias Invoke-Claude

set-alias claude $PSScriptRoot\Invoke-Claude.ps1 -scope global
Export-ModuleMember -Alias claude

# Every other agent in Agents.psd1 gets an alias (codex) pointing at a launcher function
# (Invoke-Codex) that names its agent to Invoke-Agent. The name is bound into the function,
# not read from the invocation: a call through '&' reports '&' as its invocation name.
. "$PSScriptRoot\AgentCatalog.ps1"
$agentLauncher = Join-Path $PSScriptRoot 'Invoke-Agent.ps1'
$agentAliases = @(Get-AgentDefinition | Where-Object Key -ne 'claude' | ForEach-Object Key)
foreach ($agentAlias in $agentAliases) {
    $launcherName = 'Invoke-' + (Get-Culture).TextInfo.ToTitleCase($agentAlias)
    Set-Item -Path "function:global:$launcherName" -Value ([scriptblock]::Create("& '$agentLauncher' -Agent $agentAlias @args"))
    Set-Alias -Name $agentAlias -Value $launcherName -Scope Global
}
Set-Alias -Name Invoke-Agent -Value $agentLauncher -Scope Global
Export-ModuleMember -Alias ($agentAliases + 'Invoke-Agent')
Export-ModuleMember -Function Get-Agent, Install-Agent
Register-ArgumentCompleter -CommandName ($agentAliases + 'Invoke-Agent', 'Invoke-Agent.ps1') -ParameterName 'AgentProfile' -ScriptBlock {
    param($commandName, $parameterName, $wordToComplete, $commandAst, $fakeBoundParameters)
    $agentName = if ($fakeBoundParameters.Agent) { $fakeBoundParameters.Agent } else { [IO.Path]::GetFileNameWithoutExtension($commandName) }
    Get-ClaudeProfile -Agent $agentName | Where-Object { $_.Name -like "$wordToComplete*" } | ForEach-Object {
        [System.Management.Automation.CompletionResult]::new($_.Name, $_.Name, 'ParameterValue', $(if ($_.description) { $_.description } else { $_.Name }))
    }
}

# Internal helper, dot-sourced but not exported: Register-PwshSessionMcp needs it.
. "$PSScriptRoot\Get-ClaudeExecutable.ps1"

# Startup profiles, so -ClaudeProfile can be completed with Tab - which is what
# makes selecting one quick rather than something to look up first.
. "$PSScriptRoot\ClaudeProfiles.ps1"
Register-ArgumentCompleter -CommandName 'claude', 'Invoke-Claude', 'Invoke-Claude.ps1' -ParameterName 'ClaudeProfile' -ScriptBlock {
    param($commandName, $parameterName, $wordToComplete, $commandAst, $fakeBoundParameters)
    Get-ClaudeProfile |
        Where-Object { $_.Name -like "$wordToComplete*" } |
        ForEach-Object {
            $tip = if ($_.description) { $_.description } else { $_.Name }
            [System.Management.Automation.CompletionResult]::new($_.Name, $_.Name, 'ParameterValue', $tip)
        }
}

# Sessions are named after conversation titles, which have spaces: completing one saves the quoting.
Register-ArgumentCompleter -CommandName 'Enter-ClaudePwshSession', 'Get-ClaudePwshSession' -ParameterName 'Name' -ScriptBlock {
    param($commandName, $parameterName, $wordToComplete, $commandAst, $fakeBoundParameters)
    $typed = $wordToComplete.Trim("'", '"')
    Get-ClaudePwshSession |
        Where-Object { $_.Name -like "$typed*" } |
        ForEach-Object {
            $quoted = "'$($_.Name.Replace("'", "''"))'"
            [System.Management.Automation.CompletionResult]::new($quoted, $_.Name, 'ParameterValue', "$($_.Project) (process $($_.Id))")
        }
}

# Dot-sourced but not exported: helpers the exported cmdlets share. Keeping
# them out of Export-ModuleMember is what stops a module-internal name from
# shadowing something in the caller's session.
$privateFunctions = @(
    'Protect-PwrAgentSecret'
    'Get-PwrAgentSessionState'
    'Get-ClaudeConversationTitle'
)
foreach ($fn in $privateFunctions) { . "$PSScriptRoot\$fn.ps1" }

$functions = @(
    'Enable-ClaudeMemoryRedirect'
    'Test-IsModuleUpToDate'
    'Start-PwshSessionMcpServer'
    'Register-PwshSessionMcp'
    'Show-Context'
    'Save-Context'
    'Import-Context'
    'Sync-ClaudeSkills'
    'Invoke-JsFunction'
    'Get-ClaudePwshSession'
    'Enter-ClaudePwshSession'
)
foreach ($fn in $functions) { . "$PSScriptRoot\$fn.ps1" }
Export-ModuleMember -Function $functions
