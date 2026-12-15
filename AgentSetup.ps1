<#
    Gives a non-Claude agent what Claude Code gets from Invoke-Claude: the Pwsh MCP server
    registered in its own config, its built-in shell taken away, the skills linked where it
    reads them, and AGENT-core.md written into its user-level instructions file inside a
    block PwrAgent owns and rewrites.
#>

function Get-PwshMcpArgument {
    @('-NoLogo', '-NoProfile', '-File', (Join-Path $PSScriptRoot 'mcp-server.ps1'))
}

function Update-JsonConfig {
    # Reads a JSON settings file (comments allowed), applies a change to the hashtable, writes it back.
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][scriptblock]$Change)
    $config = if (Test-Path -LiteralPath $Path) { Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable } else { @{} }
    if (-not $config) { $config = @{} }
    $before = $config | ConvertTo-Json -Depth 100 -Compress
    & $Change $config
    if (($config | ConvertTo-Json -Depth 100 -Compress) -eq $before) { return $false }
    $null = New-Item -ItemType Directory (Split-Path $Path) -Force
    $config | ConvertTo-Json -Depth 100 | Set-Content -LiteralPath $Path -Encoding utf8NoBOM
    $true
}

function Register-AgentMcp {
    <#
    .SYNOPSIS
        Registers the Pwsh MCP server with a non-Claude agent, in that agent's user config.
    .DESCRIPTION
        Idempotent: an entry already pointing at this module is left alone.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][pscustomobject]$Agent, [string]$ServerName = 'Pwsh')

    $serverArgs = Get-PwshMcpArgument
    $serverScript = $serverArgs[-1]
    $agentPath = Get-AgentExecutable -Name $Agent.Executable
    switch ($Agent.Mcp) {
        { $_ -in 'CodexCli', 'GrokCli', 'AgyCli' } {
            # These keep their own config format; their 'mcp add' writes it. 'mcp list' shows the
            # command line, so an entry already naming this module's server script is current.
            $listed = (& $agentPath mcp list 2>&1) -join "`n"
            if ($listed.Contains($serverScript)) { Write-Verbose "$($Agent.Name) already has the $ServerName server."; return }
            if (-not $PSCmdlet.ShouldProcess($Agent.Name, "Register MCP server '$ServerName'")) { return }
            if ($listed -match "(?m)^\s*$ServerName\b") { & $agentPath mcp remove $ServerName *> $null }
            $output = & $agentPath mcp add $ServerName -- pwsh @serverArgs 2>&1
            if (-not ((& $agentPath mcp list 2>&1) -join "`n").Contains($serverScript)) {
                Write-Warning "$($Agent.Name): could not register the $ServerName MCP server: $($output -join ' ')"
            }
        }
        'QwenJson' {
            $path = Join-Path $HOME '.qwen' 'settings.json'
            if ($PSCmdlet.ShouldProcess($path, "Register MCP server '$ServerName'")) {
                $null = Update-JsonConfig -Path $path -Change { param($c) if (-not $c.mcpServers) { $c.mcpServers = @{} }; $c.mcpServers[$ServerName] = @{ command = 'pwsh'; args = $serverArgs; trust = $true } }
            }
        }
        'CopilotJson' {
            $path = Join-Path $HOME '.copilot' 'mcp-config.json'
            if ($PSCmdlet.ShouldProcess($path, "Register MCP server '$ServerName'")) {
                $null = Update-JsonConfig -Path $path -Change { param($c) if (-not $c.mcpServers) { $c.mcpServers = @{} }; $c.mcpServers[$ServerName] = @{ type = 'local'; command = 'pwsh'; args = $serverArgs; tools = @('*') } }
            }
        }
        'OpencodeJson' {
            $path = Join-Path $HOME '.config' 'opencode' 'opencode.json'
            if ($PSCmdlet.ShouldProcess($path, "Register MCP server '$ServerName'")) {
                $null = Update-JsonConfig -Path $path -Change { param($c) if (-not $c.mcp) { $c.mcp = @{} }; $c.mcp[$ServerName] = @{ type = 'local'; command = @('pwsh') + $serverArgs; enabled = $true } }
            }
        }
        default { Write-Verbose "$($Agent.Name): no known way to register an MCP server; launching without the Pwsh session." }
    }
}

function Set-AgentShellDenial {
    <#
    .SYNOPSIS
        Takes the built-in shell away from an agent whose only way to do that is its config.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][pscustomobject]$Agent)

    switch ($Agent.DenyShell) {
        'OpencodeBashDeny' {
            $path = Join-Path $HOME '.config' 'opencode' 'opencode.json'
            if ($PSCmdlet.ShouldProcess($path, 'Deny the bash tool')) {
                $null = Update-JsonConfig -Path $path -Change { param($c) if (-not $c.permission) { $c.permission = @{} }; $c.permission['bash'] = 'deny' }
            }
        }
        'AgyCommandDeny' {
            # command(*) matches every command run_command would start.
            $path = Join-Path $HOME '.gemini' 'antigravity-cli' 'settings.json'
            if ($PSCmdlet.ShouldProcess($path, 'Deny every terminal command')) {
                $null = Update-JsonConfig -Path $path -Change {
                    param($c)
                    if (-not $c.permissions) { $c.permissions = @{} }
                    $deny = @($c.permissions.deny | Where-Object { $_ })
                    if ($deny -notcontains 'command(*)') { $c.permissions['deny'] = $deny + 'command(*)' }
                }
            }
        }
    }
}

function Set-AgentDirective {
    <#
    .SYNOPSIS
        Writes the core directives into a non-Claude agent's user-level instructions file.
    .DESCRIPTION
        Only the text between PwrAgent's markers is rewritten; anything else in the file is kept.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][pscustomobject]$Agent)

    if (-not $Agent.Instructions) { Write-Verbose "$($Agent.Name): no user-level instructions file known."; return }
    $path = Join-Path $HOME ($Agent.Instructions -replace '/', [IO.Path]::DirectorySeparatorChar)
    $begin = '<!-- PwrAgent directives: begin (rewritten on every launch) -->'
    $end = '<!-- PwrAgent directives: end -->'
    $directives = (Get-AgentCoreDirective | ForEach-Object { (Get-Content -LiteralPath $_ -Raw).Trim() }) -join "`n`n"
    $block = "$begin`n$directives`n$end"

    $text = if (Test-Path -LiteralPath $path) { Get-Content -LiteralPath $path -Raw } else { '' }
    $pattern = [regex]::Escape($begin) + '.*?' + [regex]::Escape($end)
    $new = if ($text -match $pattern) { [regex]::Replace($text, "(?s)$pattern", { $block }) } else { ($text.TrimEnd() + "`n`n" + $block).TrimStart() }
    if ($new -eq $text) { return }
    if ($PSCmdlet.ShouldProcess($path, 'Write the core directives')) {
        $null = New-Item -ItemType Directory (Split-Path $path) -Force
        Set-Content -LiteralPath $path -Value "$new`n" -Encoding utf8NoBOM -NoNewline
    }
}

function Set-AgentMcpApproval {
    <#
    .SYNOPSIS
        Lets every tool of the Pwsh MCP server run without asking, in agents whose config says so.
    .DESCRIPTION
        The session is the agent's only shell, so a prompt on each call would stop every command.
        Copilot and Grok take this as launch arguments instead (McpAllowArgs in Agents.psd1), and
        Qwen as the trust flag Register-AgentMcp writes.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][pscustomobject]$Agent, [string]$ServerName = 'Pwsh')

    switch ($Agent.McpApproval) {
        'ClaudeAllow' {
            Add-JsonListEntry -Path (Join-Path $HOME '.claude' 'settings.json') -Parent 'permissions' -List 'allow' -Entry "mcp__$ServerName"
        }
        'AgyAllow' {
            Add-JsonListEntry -Path (Join-Path $HOME '.gemini' 'antigravity-cli' 'settings.json') -Parent 'permissions' -List 'allow' -Entry "mcp($ServerName/*)"
        }
        'OpencodeAllow' {
            # opencode names an MCP tool <server>_<tool>.
            $path = Join-Path $HOME '.config' 'opencode' 'opencode.json'
            if ($PSCmdlet.ShouldProcess($path, "Allow every $ServerName tool")) {
                $null = Update-JsonConfig -Path $path -Change { param($c) if (-not $c.permission) { $c.permission = @{} }; $c.permission["$($ServerName)_*"] = 'allow' }
            }
        }
        'CodexApprove' {
            $path = Join-Path $HOME '.codex' 'config.toml'
            if (-not (Test-Path -LiteralPath $path)) { return }
            $text = Get-Content -LiteralPath $path -Raw
            $table = [regex]::Match($text, "(?ms)^\[mcp_servers\.$ServerName\]\r?\n.*?(?=^\[|\z)")
            if (-not $table.Success -or $table.Value -match '(?m)^default_tools_approval_mode\s*=\s*"approve"') { return }
            $newTable = ($table.Value -replace '(?m)^default_tools_approval_mode\s*=.*\r?\n', '').TrimEnd() + "`ndefault_tools_approval_mode = `"approve`"`n`n"
            if ($PSCmdlet.ShouldProcess($path, "Approve every $ServerName tool")) {
                Set-Content -LiteralPath $path -Value ($text.Remove($table.Index, $table.Length).Insert($table.Index, $newTable)) -Encoding utf8NoBOM -NoNewline
            }
        }
    }
}

function Add-JsonListEntry {
    # Adds one entry to a list inside a JSON settings file, leaving the rest of the file as it is.
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$Path, [string]$Parent, [string]$List, [string]$Entry)
    if ($PSCmdlet.ShouldProcess($Path, "Add '$Entry' to $Parent.$List")) {
        $null = Update-JsonConfig -Path $Path -Change {
            param($c)
            if (-not $c[$Parent]) { $c[$Parent] = @{} }
            $entries = @($c[$Parent][$List] | Where-Object { $_ })
            if ($entries -notcontains $Entry) { $c[$Parent][$List] = $entries + $Entry }
        }
    }
}
