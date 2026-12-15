# The console agents PwrAgent knows. Each key is also the alias that launches it.
#
#   Executable    command name on PATH
#   Install       per platform: Windows, Unix (macOS and Linux), or Any; run through pwsh
#   Mcp           how the Pwsh MCP server is registered (Register-AgentMcp); claude registers its own
#   DenyShellArgs launch arguments that take the agent's built-in shell away, so the Pwsh
#                 MCP session is its only shell
#   DenyShell     a config change that does the same, for an agent with no such argument
#   Instructions  user-level instructions file, relative to home, that receives AGENT-core.md
#   Skills        user-level skills directory, relative to home, that Sync-ClaudeSkills links into
#   McpApproval   a config change that lets every Pwsh MCP tool run without asking, or
#   McpAllowArgs  launch arguments that do the same
#   PromptOption  the option that starts it interactively with an opening prompt ('' when the
#                 prompt is positional), used by -AttachTerminal to make it listen to the terminal
#   Happier       the name Happier launches it by (happier <name>), or absent when it cannot
@{
    claude   = @{
        Name       = 'Claude Code'
        Executable = 'claude'
        Install    = @{ Windows = 'irm https://claude.ai/install.ps1 | iex'; Unix = 'curl -fsSL https://claude.ai/install.sh | bash' }
        Skills     = '.claude/skills'
        McpApproval  = 'ClaudeAllow'
        Happier    = 'claude'
    }
    agy      = @{
        Name         = 'Antigravity CLI'
        Executable   = 'agy'
        Install      = @{ Windows = 'winget install --id Google.AntigravityCLI --exact --silent'; Unix = 'curl -fsSL https://antigravity.google/cli/install.sh | bash' }
        Mcp          = 'AgyCli'
        DenyShell    = 'AgyCommandDeny'
        Instructions = '.gemini/GEMINI.md'
        Skills       = '.agents/skills'
        McpApproval  = 'AgyAllow'
        PromptOption  = '-i'
    }
    codex    = @{
        Name          = 'Codex CLI'
        Executable    = 'codex'
        Install       = @{ Any = 'npm install --global @openai/codex' }
        Mcp           = 'CodexCli'
        # shell_tool and unified_exec are the two features that give Codex a shell.
        DenyShellArgs = @('--disable', 'shell_tool', '--disable', 'unified_exec')
        Instructions  = '.codex/AGENTS.md'
        Skills        = '.agents/skills'
        McpApproval   = 'CodexApprove'
        PromptOption  = ''
        Happier       = 'codex'
    }
    copilot  = @{
        Name          = 'GitHub Copilot CLI'
        Executable    = 'copilot'
        Install       = @{ Any = 'npm install --global @github/copilot' }
        Mcp           = 'CopilotJson'
        # shell() with no argument matches every shell command; deny wins over every allow.
        DenyShellArgs = @('--deny-tool', 'shell')
        Instructions  = '.copilot/copilot-instructions.md'
        Skills        = '.agents/skills'
        McpAllowArgs  = @('--allow-tool', 'Pwsh')
        PromptOption  = '-i'
    }
    grok     = @{
        Name          = 'Grok Build'
        Executable    = 'grok'
        Install       = @{ Windows = 'irm https://x.ai/cli/install.ps1 | iex'; Unix = 'curl -fsSL https://x.ai/cli/install.sh | bash' }
        Mcp           = 'GrokCli'
        DenyShellArgs = @('--disallowed-tools', 'Bash')
        Instructions  = '.grok/AGENTS.md'
        Skills        = '.agents/skills'
        McpAllowArgs  = @('--allow', 'mcp__Pwsh')
        PromptOption  = ''
    }
    qwen     = @{
        Name          = 'Qwen Code'
        Executable    = 'qwen'
        Install       = @{ Any = 'npm install --global @qwen-code/qwen-code' }
        Mcp           = 'QwenJson'
        DenyShellArgs = @('--exclude-tools', 'run_shell_command')
        Instructions  = '.qwen/QWEN.md'
        Skills        = '.qwen/skills'
        PromptOption  = '-i'
    }
    opencode = @{
        Name         = 'opencode'
        Executable   = 'opencode'
        Install      = @{ Any = 'npm install --global opencode-ai' }
        Mcp          = 'OpencodeJson'
        DenyShell    = 'OpencodeBashDeny'
        Instructions = '.config/opencode/AGENTS.md'
        Skills       = '.agents/skills'
        McpApproval  = 'OpencodeAllow'
        PromptOption  = '--prompt'
        Happier      = 'opencode'
    }
}
