<#
    Gives a non-Claude agent what Claude Code gets from Invoke-Claude: the Pwsh MCP server,
    registered in that agent's own config, and the core directives, written into its
    user-level instructions file inside a block PwrAgent owns and rewrites.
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
    switch ($Agent.Mcp) {
        'CodexToml' {
            $path = Join-Path $HOME '.codex' 'config.toml'
            $text = if (Test-Path -LiteralPath $path) { Get-Content -LiteralPath $path -Raw } else { '' }
            # TOML literal strings ('...') take a Windows path without escaping.
            $quoted = ($serverArgs | ForEach-Object { "'$_'" }) -join ', '
            $table = "[mcp_servers.$ServerName]`ncommand = 'pwsh'`nargs = [$quoted]`n"
            if ($text.Contains($table)) { Write-Verbose "Codex already has the $ServerName server."; return }
            $text = [regex]::Replace($text, "(?ms)^\[mcp_servers\.$ServerName\]\r?\n.*?(?=^\[|\z)", '')
            if ($PSCmdlet.ShouldProcess($path, "Register MCP server '$ServerName'")) {
                $null = New-Item -ItemType Directory (Split-Path $path) -Force
                Set-Content -LiteralPath $path -Value ($text.TrimEnd() + "`n`n" + $table).TrimStart() -Encoding utf8NoBOM -NoNewline
            }
        }
        'QwenJson' {
            $path = Join-Path $HOME '.qwen' 'settings.json'
            if ($PSCmdlet.ShouldProcess($path, "Register MCP server '$ServerName'")) {
                $null = Update-JsonConfig -Path $path -Change { param($c) if (-not $c.mcpServers) { $c.mcpServers = @{} }; $c.mcpServers[$ServerName] = @{ command = 'pwsh'; args = $serverArgs } }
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
    $directives = (Get-ClaudeCoreDirective | ForEach-Object { (Get-Content -LiteralPath $_ -Raw).Trim() }) -join "`n`n"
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
