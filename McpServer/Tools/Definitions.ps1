function Get-ToolDefinition {
    # Paid for on every request, in the main session and every subagent, so every word here earns its place.
    @(
        @{
            name        = 'Exec'
            description = 'Run PowerShell in the persistent pwsh session (variables, modules and location survive). Output over 2000 chars is parked in $PwrOutN; full=true returns all. background=true runs it as a job; output lands in $<name>Results.'
            inputSchema = @{
                type       = 'object'
                properties = @{
                    code           = @{ type = 'string';  description = 'PowerShell code.' }
                    file           = @{ type = 'string';  description = 'Path of a .ps1 to run instead of code.' }
                    arguments      = @{ type = @('object', 'array'); description = 'Arguments for file: object = named, array = positional.' }
                    background     = @{ type = 'boolean'; description = 'Run as a job; return at once.' }
                    name           = @{ type = 'string';  description = 'Job name.' }
                    full           = @{ type = 'boolean'; description = 'Return all output, unparked.' }
                    timeoutSeconds = @{ type = 'integer'; description = 'Default 10, max 600. Longer work: background=true.' }
                }
                required   = @()
            }
        },
        @{
            name        = 'Wait'
            description = 'Wait for a background job; output in $<name>Results.'
            inputSchema = @{
                type       = 'object'
                properties = @{
                    name           = @{ type = 'string';  description = 'Job name.' }
                    timeoutSeconds = @{ type = 'integer'; description = 'Default 30, max 300.' }
                }
                required   = @('name')
            }
        },
        @{
            name        = 'Jobs'
            description = 'List background jobs and their result variables.'
            inputSchema = @{ type = 'object'; properties = @{}; required = @() }
        },
        @{
            name        = 'State'
            description = 'Session state: pid, location, uptime, modules, variable count.'
            inputSchema = @{ type = 'object'; properties = @{}; required = @() }
        },
        @{
            name        = 'Listen'
            description = 'Wait for a message from the terminal attached to this session; returns when one arrives. Answer it with Reply, then call Listen again.'
            inputSchema = @{ type = 'object'; properties = @{}; required = @() }
        },
        @{
            name        = 'Reply'
            description = 'Answer message N from the attached terminal. Its sender reads the answer there and does not see the conversation.'
            inputSchema = @{
                type       = 'object'
                properties = @{
                    number   = @{ type = 'integer'; description = 'The number attribute of the message.' }
                    text     = @{ type = 'string';  description = 'The answer.' }
                    progress = @{ type = 'boolean'; description = 'Report where the work is, without answering yet.' }
                }
                required   = @('number', 'text')
            }
        },
        @{
            name        = 'Reset'
            description = 'Discard the session and start clean. Main session only, when it is wedged.'
            inputSchema = @{ type = 'object'; properties = @{}; required = @() }
        }
    )
}
