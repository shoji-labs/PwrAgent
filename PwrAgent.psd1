#
# Module manifest for module 'PwrAgent'
#
#
# Generated on: 4/14/2026
#

@{

# Script module or binary module file associated with this manifest.
RootModule = 'PwrAgent.psm1'

# Version number of this module.
ModuleVersion = '0.7.0' # x-release-please-version

# Supported PSEditions
# CompatiblePSEditions = @()

# ID used to uniquely identify this module
GUID = 'c13212d5-d88e-4181-98e1-d1f2bfd57c2d'

# Author of this module
Author = 'Shoji Labs'

# Company or vendor of this module
CompanyName = 'Shoji Labs'

# Copyright statement for this module
Copyright = 'Copyright (C) 2026 Shoji Labs'

# Description of the functionality provided by this module
Description = 'Runs console coding agents - Claude Code, Codex, Copilot, Antigravity, Grok Build, Qwen Code, opencode - from PowerShell with a persistent PowerShell session (MCP), shared directives, skills and profiles, and Happier for driving them from a phone. The alias picks the agent: claude, codex, copilot, agy, grok, qwen, opencode.'

# Minimum version of the PowerShell engine required by this module
PowerShellVersion = '5.1'

# Name of the PowerShell host required by this module
# PowerShellHostName = ''

# Minimum version of the PowerShell host required by this module
# PowerShellHostVersion = ''

# Minimum version of Microsoft .NET Framework required by this module. This prerequisite is valid for the PowerShell Desktop edition only.
# DotNetFrameworkVersion = ''

# Minimum version of the common language runtime (CLR) required by this module. This prerequisite is valid for the PowerShell Desktop edition only.
# ClrVersion = ''

# Processor architecture (None, X86, Amd64) required by this module
# ProcessorArchitecture = ''

# Modules that must be imported into the global environment prior to importing this module
# RequiredModules = @(@{ModuleName = 'PwrBuild'; ModuleVersion = '0.1.0'; })

# Assemblies that must be loaded prior to importing this module
# RequiredAssemblies = @()

# Script files (.ps1) that are run in the caller's environment prior to importing this module.
# ScriptsToProcess = @()

# Type files (.ps1xml) to be loaded when importing this module
# TypesToProcess = @()

# Format files (.ps1xml) to be loaded when importing this module
FormatsToProcess = 'PwrAgent.format.ps1xml'

# Modules to import as nested modules of the module specified in RootModule/ModuleToProcess
# NestedModules = @()

# Functions to export from this module, for best performance, do not use wildcards and do not delete the entry, use an empty array if there are no functions to export.
FunctionsToExport = 'Invoke-Claude', 'Start-PwshSessionMcpServer', 'Register-PwshSessionMcp', 'Show-Context', 'Save-Context', 'Import-Context', 'Enable-ClaudeMemoryRedirect', 'Test-IsModuleUpToDate', 'Sync-ClaudeSkills', 'Invoke-JsFunction', 'Get-ClaudePwshSession', 'Enter-ClaudePwshSession', 'Get-Agent', 'Install-Agent'

# Cmdlets to export from this module, for best performance, do not use wildcards and do not delete the entry, use an empty array if there are no cmdlets to export.
CmdletsToExport = @()

# Variables to export from this module
# VariablesToExport = @()

# Aliases to export from this module, for best performance, do not use wildcards and do not delete the entry, use an empty array if there are no aliases to export.
AliasesToExport = 'claude', 'codex', 'copilot', 'agy', 'grok', 'qwen', 'opencode', 'Invoke-Agent'

# DSC resources to export from this module
# DscResourcesToExport = @()

# List of all modules packaged with this module
# ModuleList = @()

# List of all files packaged with this module
FileList = 'CLAUDE.md', 'Agents.psd1'

# Private data to pass to the module specified in RootModule/ModuleToProcess. This may also contain a PSData hashtable with additional module metadata used by PowerShell.
PrivateData = @{

    PSData = @{

        # Tags applied to this module. These help with module discovery in online galleries.
        Tags = 'AI','agent','claude-code','codex','copilot','grok','qwen','opencode','antigravity','happier','mcp','powershell-tool'

        # A URL to the license for this module.
        # LicenseUri = ''

        # A URL to the main website for this project.
        ProjectUri = "https://github.com/shoji-labs/PwrAgent"

        # A URL to an icon representing this module.
        # IconUri = ''

        # ReleaseNotes of this module
        ReleaseNotes = 'See full history: https://github.com/shoji-labs/PwrAgent/blob/main/CHANGELOG.md'

        # Prerelease string of this module
        # Prerelease = ''

        # Flag to indicate whether the module requires explicit user acceptance for install/update/save
        # RequireLicenseAcceptance = $false

        # External dependent modules of this module
        ExternalModuleDependencies = @('PwrBuild')

    } # End of PSData hashtable

} # End of PrivateData hashtable

# HelpInfo URI of this module
# HelpInfoURI = ''

# Default prefix for commands exported from this module. Override the default prefix using Import-Module -Prefix.
# DefaultCommandPrefix = ''

}

