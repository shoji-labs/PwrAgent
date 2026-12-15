# The console agents PwrAgent knows. Each key is also the alias that launches it.
#
#   Executable   command name on PATH
#   Install      per platform: Windows, Unix (macOS and Linux), or Any; run through pwsh
#   Mcp          how the Pwsh MCP server is registered for it (see Register-AgentMcp), or absent
#   Instructions user-level instructions file, relative to the home directory, that
#                receives the core directives in a PwrAgent-managed block, or absent
#   Happier      the name Happier launches it by (happier <name>), or absent when
#                Happier cannot host it
@{
    claude   = @{
        Name       = 'Claude Code'
        Executable = 'claude'
        Install    = @{ Windows = 'irm https://claude.ai/install.ps1 | iex'; Unix = 'curl -fsSL https://claude.ai/install.sh | bash' }
        Happier    = 'claude'
    }
    agy      = @{
        Name       = 'Antigravity CLI'
        Executable = 'agy'
        Install    = @{ Windows = 'winget install --id Google.AntigravityCLI --exact --silent'; Unix = 'curl -fsSL https://antigravity.google/cli/install.sh | bash' }
    }
    codex    = @{
        Name         = 'Codex CLI'
        Executable   = 'codex'
        Install      = @{ Any = 'npm install --global @openai/codex' }
        Mcp          = 'CodexToml'
        Instructions = '.codex/AGENTS.md'
        Happier      = 'codex'
    }
    copilot  = @{
        Name         = 'GitHub Copilot CLI'
        Executable   = 'copilot'
        Install      = @{ Any = 'npm install --global @github/copilot' }
        Mcp          = 'CopilotJson'
        Instructions = '.copilot/copilot-instructions.md'
    }
    grok     = @{
        Name       = 'Grok Build'
        Executable = 'grok'
        Install    = @{ Windows = 'irm https://x.ai/cli/install.ps1 | iex'; Unix = 'curl -fsSL https://x.ai/cli/install.sh | bash' }
    }
    qwen     = @{
        Name         = 'Qwen Code'
        Executable   = 'qwen'
        Install      = @{ Any = 'npm install --global @qwen-code/qwen-code' }
        Mcp          = 'QwenJson'
        Instructions = '.qwen/QWEN.md'
    }
    opencode = @{
        Name         = 'opencode'
        Executable   = 'opencode'
        Install      = @{ Any = 'npm install --global opencode-ai' }
        Mcp          = 'OpencodeJson'
        Instructions = '.config/opencode/AGENTS.md'
        Happier      = 'opencode'
    }
}
