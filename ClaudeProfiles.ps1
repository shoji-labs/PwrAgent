<#
    Named PwrAgent startup profiles: a JSON file per profile holding the
    settings you would otherwise retype - which model, which window, which
    environment - so a session is selected by name instead of by flags.

    Discovery follows the same rule as skills: every PSModulePath *parent* repo
    is checked for a 'claude-profiles' directory. Nothing is hardcoded, so a
    differently located repo, or a second machine with its own set, works
    unchanged and needs no configuration.

    Schema (every field optional):
    {
      "description":   "one line, shown by -ListProfiles",
      "local":         true,
      "model":         "qwen3-coder-64k:latest",
      "contextTokens": 65536,
      "env":           { "MAX_MCP_OUTPUT_TOKENS": "8192" },
      "args":          ["--max-turns", "40"]
    }
#>

function Get-ClaudeProfileDirectory {
    [CmdletBinding()]
    param()

    $dirs = [System.Collections.Generic.List[string]]::new()

    foreach ($modulePath in ($env:PSModulePath -split [System.IO.Path]::PathSeparator)) {
        if ([string]::IsNullOrWhiteSpace($modulePath)) { continue }
        $repoRoot = Split-Path -Parent $modulePath
        if (-not $repoRoot) { continue }
        # agent-profiles holds profiles for any agent; claude-profiles is the older name, still read.
        foreach ($leaf in 'agent-profiles', 'claude-profiles') {
            $candidate = Join-Path $repoRoot $leaf
            if (Test-Path -LiteralPath $candidate) { $dirs.Add((Resolve-Path -LiteralPath $candidate).Path) }
        }
    }

    # Escape hatch for a profiles directory that is not beside a Modules dir.
    foreach ($extra in @($env:AGENT_PROFILE_DIRS, $env:CLAUDE_PROFILE_DIRS) | Where-Object { $_ }) {
        foreach ($d in ($extra -split [System.IO.Path]::PathSeparator)) {
            if ([string]::IsNullOrWhiteSpace($d)) { continue }
            if (Test-Path -LiteralPath $d) { $dirs.Add((Resolve-Path -LiteralPath $d).Path) }
        }
    }

    return @($dirs | Select-Object -Unique)
}

function Get-ClaudeProfile {
    [CmdletBinding()]
    param(
        [string]$Name,
        # The agent alias a profile is for: its "agent" field, claude when it has none.
        [string]$Agent
    )

    $found = [System.Collections.Generic.List[object]]::new()
    foreach ($dir in Get-ClaudeProfileDirectory) {
        foreach ($file in (Get-ChildItem -LiteralPath $dir -Filter '*.json' -File -ErrorAction SilentlyContinue)) {
            if ($Name -and $file.BaseName -ne $Name) { continue }
            try {
                $json = Get-Content -LiteralPath $file.FullName -Raw | ConvertFrom-Json
            } catch {
                Write-Warning "Skipping profile '$($file.FullName)': $_"
                continue
            }
            $profileAgent = if ($json.PSObject.Properties['agent'] -and $json.agent) { [string]$json.agent } else { 'claude' }
            if ($Agent -and $profileAgent -ne $Agent) { continue }
            $json | Add-Member -NotePropertyName 'Agent' -NotePropertyValue $profileAgent -Force
            $json | Add-Member -NotePropertyName 'Name' -NotePropertyValue $file.BaseName -Force
            $json | Add-Member -NotePropertyName 'Path' -NotePropertyValue $file.FullName -Force
            # Tagged so PwrAgent.format.ps1xml owns the rendering: -ListProfiles
            # returns these objects rather than printing a table of its own.
            $json.PSObject.TypeNames.Insert(0, 'PwrAgent.Profile')
            $found.Add($json)
        }
    }

    # First definition wins, so a personal repo earlier on PSModulePath can
    # shadow a shared one by name rather than conflicting with it.
    return @($found | Group-Object Name | ForEach-Object { $_.Group[0] } | Sort-Object Name)
}

function Resolve-ClaudeProfile {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Name, [string]$Agent = 'claude')

    # Not $profile: that is the automatic variable holding the pwsh profile path.
    $claudeProfile = Get-ClaudeProfile -Name $Name -Agent $Agent | Select-Object -First 1
    if ($claudeProfile) { return $claudeProfile }

    $available = (Get-ClaudeProfile -Agent $Agent | ForEach-Object { $_.Name }) -join ', '
    $dirs = (Get-ClaudeProfileDirectory) -join ', '
    if ($available) {
        throw "No PwrAgent profile named '$Name'. Available: $available"
    }
    throw "No PwrAgent profile named '$Name', and no profiles were found. Searched: $(if ($dirs) { $dirs } else { '<no claude-profiles directory on any PSModulePath parent>' })"
}

function Show-ClaudeProfile {
    <#
        Returns the profiles as objects and lets the formatting engine render
        them through PwrAgent.format.ps1xml. Deliberately not a hand-rolled
        table: a Write-Host one cannot be captured, suppressed or piped, and
        forces one layout on every caller.
    #>
    [CmdletBinding()]
    [OutputType('PwrAgent.Profile')]
    param([string]$Agent)

    # Invoke-Claude.ps1 is often run by path, without the module import that
    # loads FormatsToProcess, and an unregistered view renders as a property
    # dump. Registering here costs nothing on a normal launch. Idempotent.
    $formatFile = Join-Path $PSScriptRoot 'PwrAgent.format.ps1xml'
    if (Test-Path -LiteralPath $formatFile) {
        Update-FormatData -PrependPath $formatFile -ErrorAction SilentlyContinue
    }

    $claudeProfiles = Get-ClaudeProfile -Agent $Agent
    if (-not $claudeProfiles) {
        Write-Warning "No PwrAgent profiles found. Create <repo>\agent-profiles\<name>.json beside a Modules directory, or set AGENT_PROFILE_DIRS."
        return
    }

    return $claudeProfiles
}
