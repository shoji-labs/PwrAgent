function Register-PwshSessionMcp {
    <#
    .SYNOPSIS
        Registers the Pwsh MCP server with Claude Code, at user scope.
    .DESCRIPTION
        Claude Code starts an MCP server itself; nothing can start one on its
        behalf. "Auto start" therefore means "always registered", so the server
        is launched by the client on every session with no manual setup.

        Idempotent and self-healing, like Sync-ClaudeSkills: a new machine, a
        cleared config, or a moved module path is fixed on the next launch.

        The check is a read of .claude.json (~/.claude.json, or the copy under
        ~/.claude that a sandboxed Claude Code wrapper uses). The write is
        delegated to
        `claude mcp add`, never a round-trip of that file: it also holds project
        history and settings, and re-serialising it risks losing data to
        ConvertTo-Json depth limits.
    .PARAMETER HomeDir
        Home directory holding .claude.json. Defaults to the user profile.
    .PARAMETER ConfigDir
        Claude Code's CLAUDE_CONFIG_DIR for the session being launched. When set,
        .claude.json is read from here instead of HomeDir, and the claude mcp
        calls run with it, so the entry lands where that session looks.
    .PARAMETER ServerName
        Registered name. Defaults to Pwsh, which makes the tools appear as
        mcp__Pwsh__Exec and friends. With -ComputerName it defaults to
        Pwsh_<ComputerName>, so each machine's tools are named, and permitted,
        separately.
    .PARAMETER ComputerName
        Register a server whose session runs on another machine over ssh. May be
        an alias from ~/.ssh/config, which then supplies port, user and key. The
        machine needs pwsh 7 and a 'Subsystem powershell' line in its sshd_config.
    .PARAMETER Port
        ssh port of -ComputerName. Left out, ssh decides (22, or the config alias).
    .PARAMETER UserName
        ssh user of -ComputerName. Left out, ssh decides.
    .PARAMETER KeyFilePath
        ssh identity file of -ComputerName. Left out, ssh decides.
    .PARAMETER Force
        Re-register even when the stored entry already points at this module.
    .EXAMPLE
        Register-PwshSessionMcp -ComputerName dev02_ui   # tools appear as mcp__Pwsh_dev02_ui__Exec

    .LINK
        https://shoji-labs.github.io/docs/pwragent/register-pwshsessionmcp
    #>
    [CmdletBinding(SupportsShouldProcess, HelpUri = 'https://shoji-labs.github.io/docs/pwragent/register-pwshsessionmcp')]
    param(
        [string]$HomeDir = [System.Environment]::GetFolderPath('UserProfile'),
        [string]$ConfigDir = $env:CLAUDE_CONFIG_DIR,
        [string]$ServerName,
        [string]$ComputerName,
        [int]$Port,
        [string]$UserName,
        [string]$KeyFilePath,
        [switch]$Force
    )

    if (-not $ServerName) {
        $ServerName = if ($ComputerName) { 'Pwsh_' + ($ComputerName -replace '[^A-Za-z0-9_-]', '_') } else { 'Pwsh' }
    }

    $serverScript = Join-Path $PSScriptRoot 'mcp-server.ps1'
    if (-not (Test-Path -LiteralPath $serverScript)) {
        Write-Warning "MCP server script not found, skipping registration: $serverScript"
        return
    }

    # Where the client keeps .claude.json. With ConfigDir known, only there.
    # Without it, both places: a sandboxed Claude Code wrapper may set CLAUDE_CONFIG_DIR to
    # ~/.claude for the claude it launches (its Windows sandbox cannot write
    # the home root), so `claude mcp add-json` may land in either.
    $configPaths = if ($ConfigDir) { @(Join-Path $ConfigDir '.claude.json') } else {
        @((Join-Path $HomeDir '.claude.json'), (Join-Path $HomeDir '.claude' '.claude.json'))
    }
    function Get-RegisteredEntry {
        foreach ($path in $configPaths) {
            if (-not (Test-Path -LiteralPath $path)) { continue }
            $entry = (Get-Content -LiteralPath $path -Raw | ConvertFrom-Json -AsHashtable).mcpServers.$ServerName
            if ($entry) { return [pscustomobject]@{ Path = $path; Entry = $entry } }
        }
    }
    $configPath = $configPaths[0]
    $existing = $null
    try {
        $found = Get-RegisteredEntry
        if ($found) { $existing = $found.Entry; $configPath = $found.Path }
    } catch {
        Write-Warning "Could not read Claude's .claude.json: $($_.Exception.Message). Leaving MCP registration alone."
        return
    }

    # Match on the script path rather than the whole command line, so adding a
    # flag by hand is not undone on the next launch. alwaysLoad is checked too,
    # so an entry written before it existed is upgraded instead of left behind.
    $pointsHere = $existing -and (@($existing.args) -contains $serverScript) -and $existing.alwaysLoad -and
        (-not $ComputerName -or (@($existing.args) -contains $ComputerName))
    if ($pointsHere -and -not $Force) {
        Write-Verbose "MCP server '$ServerName' already registered for this module."
        return
    }

    $claude = Get-ClaudeExecutable
    if (-not $claude) {
        Write-Warning "claude executable not found; cannot register the '$ServerName' MCP server."
        return
    }
    # Get-ClaudeExecutable returns either a FileInfo (managed install) or a
    # CommandInfo (PATH fallback); the path property name differs. Normalise
    # once so later `& $claudeExe ...` lines work for both.
    $claudeExe = $claude.Source ?? $claude.FullName

    if (-not $PSCmdlet.ShouldProcess($configPath, "Register MCP server '$ServerName'")) { return }

    # add-json, not `mcp add ... -- pwsh ...`: claude is usually an npm .ps1
    # shim, so PowerShell's own binder consumes the `--` separator and commander
    # then rejects the server's flags with "unknown option '-NoLogo'". One JSON
    # argument has no separator to lose, and ConvertTo-Json escapes the path.
    #
    # --scope user, so the session gets it in every directory. The outer
    # -NoProfile keeps the server's own host process clean; the session runspace
    # sources the whole $PROFILE chain itself.
    #
    # alwaysLoad keeps the three tools in the prompt instead of behind tool
    # search. Deferred tools arrive as names only and have to be fetched before
    # they can be called, which is exactly how a session ends up never using the
    # shell it was told to use.
    $serverArgs = @('-NoLogo', '-NoProfile', '-File', $serverScript)
    if ($ComputerName) { $serverArgs += @('-ComputerName', $ComputerName) }
    if ($Port) { $serverArgs += @('-Port', [string]$Port) }
    if ($UserName) { $serverArgs += @('-UserName', $UserName) }
    if ($KeyFilePath) { $serverArgs += @('-KeyFilePath', $KeyFilePath) }
    $spec = @{
        command    = 'pwsh'
        args       = $serverArgs
        alwaysLoad = $true
    } | ConvertTo-Json -Compress
    # A .cmd/.bat shim gets legacy argument passing: embedded quotes are not
    # escaped, cmd.exe strips them, and claude rejects the JSON as "Invalid input".
    if ($claudeExe -match '\.(cmd|bat)$') { $spec = $spec -replace '"', '\"' }

    # The claude subprocess picks its config file from CLAUDE_CONFIG_DIR, so it
    # gets the same directory as $configPath.
    $priorConfigDir = $env:CLAUDE_CONFIG_DIR
    if ($ConfigDir) { $env:CLAUDE_CONFIG_DIR = $ConfigDir }
    try {
        # An entry under this name must go before `add` will accept it.
        if ($existing) {
            Write-Verbose "Replacing stale '$ServerName' registration."
            & $claudeExe mcp remove --scope user $ServerName *> $null
        }
        $output = & $claudeExe mcp add-json --scope user $ServerName $spec 2>&1
    } finally {
        $env:CLAUDE_CONFIG_DIR = $priorConfigDir
    }

    # Confirm by re-reading rather than trusting $LASTEXITCODE: claude is often
    # an npm .ps1 shim, whose exit code may be whatever the previous command left.
    $written = $null
    try {
        $found = Get-RegisteredEntry
        if ($found) { $written = $found.Entry; $configPath = $found.Path }
    } catch { }
    if (-not ($written -and (@($written.args) -contains $serverScript))) {
        Write-Warning "Could not register the '$ServerName' MCP server: $($output -join ' ')"
        return
    }
    # `claude mcp add-json` silently strips any field it does not recognise
    # (observed on CLI 2.1.197: alwaysLoad is dropped on write). Patch the
    # file in place so the flag always ends up on disk. Keyed-off presence
    # rather than a prior comparison - a no-op write beats a silent miss.
    if (-not $written.alwaysLoad) {
        try {
            $cfg = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json -AsHashtable
            $cfg.mcpServers.$ServerName['alwaysLoad'] = $true
            $cfg | ConvertTo-Json -Depth 100 | Set-Content -LiteralPath $configPath -Encoding UTF8
            Write-Verbose "Patched '$ServerName' with alwaysLoad=true (CLI did not persist it)."
        } catch {
            Write-Warning "'$ServerName' registered, but could not patch alwaysLoad: $($_.Exception.Message)"
        }
    }

    Write-Host "Registered MCP server '$ServerName' (restart Claude to pick it up)" -ForegroundColor Cyan
}
