<#
    The agent catalog (Agents.psd1) and what reads it: which agents exist, where each is
    installed, installing them, and the two companions PwrAgent relies on - Happier, which
    hosts an agent so it can be driven from a phone, and tmux, which hosts attached terminals.
#>

function Get-AgentDefinition {
    [CmdletBinding()]
    param([string]$Name)

    $catalog = Import-PowerShellDataFile (Join-Path $PSScriptRoot 'Agents.psd1')
    $keys = if ($Name) { @($Name) } else { @($catalog.Keys | Sort-Object) }
    foreach ($key in $keys) {
        if (-not $catalog.ContainsKey($key)) { throw "No agent named '$key'. Known: $(($catalog.Keys | Sort-Object) -join ', ')." }
        [pscustomobject]($catalog[$key] + @{ Key = $key })
    }
}

function Get-AgentExecutable {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Name)

    # Application first; an npm install on Windows also leaves a .ps1 shim, which is an ExternalScript.
    $command = Get-Command $Name -CommandType Application -ErrorAction Ignore | Select-Object -First 1
    if (-not $command) { $command = Get-Command $Name -CommandType ExternalScript -ErrorAction Ignore | Select-Object -First 1 }
    if ($command) { return $command.Source }

    # User-mode installers put their binary in places a shell started before them has no PATH entry for.
    $candidates = @(
        Join-Path $HOME '.local' 'bin' $Name
        Join-Path $HOME ".$Name" 'bin' $Name
        if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA $Name 'bin' "$Name.exe" }
        if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'Programs' $Name "$Name.exe" }
        Join-Path $HOME ".$Name" 'bin' "$Name.exe"
    )
    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
    }
    Write-Verbose "No '$Name' executable found."
}

function Get-Agent {
    <#
    .SYNOPSIS
        Lists the console agents PwrAgent can launch, and where each is installed.
    .EXAMPLE
        Get-Agent | Where-Object -Not Installed

    .LINK
        https://shoji-labs.github.io/docs/pwragent/get-agent
    #>
    [CmdletBinding(HelpUri = 'https://shoji-labs.github.io/docs/pwragent/get-agent')]
    param([string]$Name)

    foreach ($agent in Get-AgentDefinition -Name $Name) {
        $path = Get-AgentExecutable -Name $agent.Executable
        [pscustomobject]@{
            PSTypeName = 'PwrAgent.Agent'
            Alias      = $agent.Key
            Name       = $agent.Name
            Installed  = [bool]$path
            Path       = $path
            Mcp        = [bool]$agent.Mcp
            Happier    = [bool]$agent.Happier
        }
    }
}

function Get-AgentInstallCommand([pscustomobject]$Agent) {
    if ($Agent.Install.Any) { return $Agent.Install.Any }
    if ($IsWindows) { return $Agent.Install.Windows }
    $Agent.Install.Unix
}

function Install-Agent {
    <#
    .SYNOPSIS
        Installs console agents with each vendor's own installer, and PwrAgent's companions.
    .DESCRIPTION
        Without -Name, every agent in the catalog that is missing. Installed agents are left
        alone unless -Force. -Companions also installs Happier and, outside Windows, tmux.
    .EXAMPLE
        Install-Agent
    .EXAMPLE
        Install-Agent -Name codex, copilot

    .LINK
        https://shoji-labs.github.io/docs/pwragent/install-agent
    #>
    [CmdletBinding(SupportsShouldProcess, HelpUri = 'https://shoji-labs.github.io/docs/pwragent/install-agent')]
    param(
        [string[]]$Name,
        [switch]$Force,
        [switch]$Companions
    )

    $agents = if ($Name) { $Name | ForEach-Object { Get-AgentDefinition -Name $_ } } else { Get-AgentDefinition }
    foreach ($agent in $agents) {
        $present = Get-AgentExecutable -Name $agent.Executable
        if ($present -and -not $Force) {
            [pscustomobject]@{ Alias = $agent.Key; Result = 'already installed'; Path = $present }
            continue
        }
        $command = Get-AgentInstallCommand $agent
        if (-not $command) { Write-Warning "$($agent.Name) has no installer for this platform."; continue }
        if (-not $PSCmdlet.ShouldProcess($agent.Name, $command)) { continue }
        Write-Verbose "Installing $($agent.Name): $command"
        $output = if ($command -match '^curl ') { & bash -c $command 2>&1 } else { & pwsh -NoProfile -Command $command 2>&1 }
        $path = Get-AgentExecutable -Name $agent.Executable
        [pscustomobject]@{ Alias = $agent.Key; Result = if ($path) { 'installed' } else { "failed: $(($output | Select-Object -Last 3) -join ' ')" }; Path = $path }
    }

    if ($Companions) {
        if (-not (Get-HappierExecutable)) {
            if ($PSCmdlet.ShouldProcess('Happier', 'npm install --global @happier-dev/cli')) {
                & npm install --global @happier-dev/cli 2>&1 | Write-Verbose
            }
        }
        [pscustomobject]@{ Alias = 'happier'; Result = if (Get-HappierExecutable) { 'installed' } else { 'missing' }; Path = Get-HappierExecutable }
        # On Windows tmux is wmux, through the tmux alias of the PwrTmux module.
        if (-not (Get-Command tmux -ErrorAction Ignore)) {
            $tmuxInstall = if ($IsWindows) { 'Install-PSResource PwrTmux -TrustRepository' } elseif ($IsMacOS) { 'brew install tmux' } else { 'sudo apt-get install -y tmux' }
            if ($PSCmdlet.ShouldProcess('tmux', $tmuxInstall)) {
                if ($IsWindows) { Install-PSResource PwrTmux -TrustRepository } else { & bash -c $tmuxInstall 2>&1 | Write-Verbose }
            }
        }
        $tmux = Get-Command tmux -ErrorAction Ignore | Select-Object -First 1
        [pscustomobject]@{ Alias = 'tmux'; Result = if ($tmux) { 'installed' } else { 'missing' }; Path = if ($tmux.CommandType -eq 'Alias') { "alias of $($tmux.Definition)" } else { $tmux.Source } }
    }
}

function Get-HappierExecutable {
    [CmdletBinding()]
    param()
    Get-AgentExecutable -Name 'happier'
}
