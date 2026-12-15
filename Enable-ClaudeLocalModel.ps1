function Enable-ClaudeLocalModel {
    <#
        .SYNOPSIS
        Point Claude Code at an ollama server - on this machine or anywhere on
        the LAN - so the session runs on that GPU instead of the API.

        .DESCRIPTION
        No adapter is needed: ollama serves an Anthropic-compatible
        /v1/messages, so the ANTHROPIC_* variables below are the whole
        integration. Tool calling and MCP work unchanged.

        Everything is resolved from parameters and from the server's own API.
        Nothing is read from OLLAMA_* environment variables: those belong to the
        machine running the server, so on Windows they describe nothing when the
        server is in a VM, a container or another host - exactly the case here.

        The context window is the part that bites. Claude Code cannot know a
        custom model's window, so it assumes 200k and auto-compacts against
        that, while ollama discards whatever overflows its real num_ctx rather
        than erroring - which presents as an agent that quietly forgets the top
        of the conversation. CLAUDE_CODE_MAX_CONTEXT_TOKENS is the only knob
        that fixes it; CLAUDE_CODE_AUTO_COMPACT_WINDOW's parser rejects anything
        below 100k.

        Fails rather than falls back. Asking for a local session and silently
        getting a billed API one is the one outcome worth an error.

        .EXAMPLE
        Enable-ClaudeLocalModel -HostName 192.0.2.10 -Model qwen3-coder:30b
        A server elsewhere on the LAN, over http on the default port.

        .EXAMPLE
        Enable-ClaudeLocalModel -Scheme https -HostName gpu.example.com -Port 443
        Scheme, host and port are independent, so a reverse-proxied server works.
    #>
    [CmdletBinding()]
    param(
        # Model tag as ollama reports it. Defaults to the only installed model,
        # and errors with the list when there is more than one to choose from.
        [string]$Model,

        # Real num_ctx the server will allocate. Resolved from the server when
        # not given; pass it when the server cannot report it.
        [int]$ContextTokens,

        # The endpoint, as three separate values so a profile can state each
        # one. These defaults are only the fallback for a -Local run with no
        # profile at all; normally scheme, host and port all come from it.
        [ValidateSet('http', 'https')]
        [string]$Scheme = 'http',

        # Not named -Host: $Host is the automatic variable for the host UI.
        [string]$HostName = 'localhost',

        [ValidateRange(1, 65535)]
        [int]$Port = 11434,

        # Container to start if the endpoint is on this machine and unreachable.
        [string]$Container = 'ollama'
    )

    # Braces are required: "$Scheme://" reads '$Scheme:' as a scope or drive
    # qualifier. "${Scheme}://" ends the name at the brace and interpolates.
    $BaseUrl = "${Scheme}://${HostName}:${Port}"
    Write-Verbose "Resolved ollama endpoint: $BaseUrl"

    # ollama resolves a bare name to its ':latest' tag, while /api/tags and
    # /api/ps both report the full tag. Comparing the two literally rejects a
    # model that is installed, and the error then lists the very name it claims
    # is missing. Normalise once here and keep the normalised form: /api/ps is
    # matched on it further down, so the window lookup was wrong the same way.
    # Only the last path segment can carry a tag - a registry host may contain a
    # colon of its own, as in 'localhost:5000/mymodel'.
    if ($Model -and $Model.Split('/')[-1] -notmatch ':') {
        $Model = "${Model}:latest"
        Write-Verbose "Normalised model to its implicit tag: $Model"
    }

    try {
        $tags = Invoke-RestMethod "$BaseUrl/api/tags" -TimeoutSec 10
    } catch {
        $reason = $_.Exception.Message
        # A container on this machine can be started; a server on another host
        # cannot, so only try locally and say plainly which case this is.
        if ($HostName -notin @('localhost', '127.0.0.1', '::1', '[::1]')) {
            throw "No ollama server at $BaseUrl ($reason). It is on another host, so start it there."
        }
        Write-Verbose "No answer from $BaseUrl ($reason); trying to start container '$Container'."
        if (-not (Start-OllamaContainer -BaseUrl $BaseUrl -Container $Container)) {
            throw "No ollama server at $BaseUrl and container '$Container' could not be started. Start it by hand, or point -LocalHost at a server elsewhere."
        }
        $tags = Invoke-RestMethod "$BaseUrl/api/tags" -TimeoutSec 10
    }

    $installed = @($tags.models | Select-Object -ExpandProperty name)
    if (-not $installed) {
        throw "ollama at $BaseUrl has no models installed. Pull one, e.g. 'ollama pull qwen3-coder:30b'."
    }

    if (-not $Model) {
        if ($installed.Count -eq 1) {
            $Model = $installed[0]
            Write-Verbose "Using the only installed model: $Model"
        } else {
            throw "Several models installed at ${BaseUrl}; pass -LocalModel to pick one: $($installed -join ', ')"
        }
    } elseif ($installed -notcontains $Model) {
        throw "Model '$Model' is not installed at $BaseUrl. Available: $($installed -join ', ')"
    }

    # Where the window number came from matters enough to report: a wrong one is
    # silent data loss, so a session should never leave it ambiguous.
    $windowSource = $null
    if ($ContextTokens -gt 0) {
        $windowSource = 'caller'
    }

    if (-not $windowSource) {
        # A loaded instance reports the num_ctx actually allocated to it.
        try {
            $loaded = (Invoke-RestMethod "$BaseUrl/api/ps" -TimeoutSec 10).models |
                Where-Object { $_.name -eq $Model } | Select-Object -First 1
            if ($loaded.context_length -gt 0) {
                $ContextTokens = [int]$loaded.context_length
                $windowSource = 'running instance'
            }
        } catch {
            Write-Verbose "Could not read $BaseUrl/api/ps: $($_.Exception.Message)"
        }
    }

    if (-not $windowSource) {
        # Not yet loaded: a num_ctx declared on the model is what the server
        # will allocate. Deliberately NOT model_info's <arch>.context_length -
        # that is the architecture's trained maximum (262144 for qwen3moe here)
        # rather than anything the server intends to allocate, so declaring it
        # would over-state the window by several times and truncate silently.
        try {
            $show = Invoke-RestMethod "$BaseUrl/api/show" -Method Post -TimeoutSec 20 `
                -ContentType 'application/json' -Body (@{ model = $Model } | ConvertTo-Json)
            $declared = [regex]::Match([string]$show.parameters, '(?m)^\s*num_ctx\s+(\d+)\s*$')
            if ($declared.Success) {
                $ContextTokens = [int]$declared.Groups[1].Value
                $windowSource = 'model num_ctx'
            }
        } catch {
            Write-Verbose "Could not read $BaseUrl/api/show: $($_.Exception.Message)"
        }
    }

    if (-not $windowSource) {
        # The server's own default is not exposed by the API, so this is the one
        # number that is a guess. Keep it conservative: under-declaring costs
        # earlier compaction, over-declaring loses the top of the conversation.
        $ContextTokens = 32768
        $windowSource = 'assumed'
        Write-Warning "Could not determine the window for '$Model' at $BaseUrl; assuming $ContextTokens tokens. Pass -LocalContextTokens, or set num_ctx on the model, if that is wrong."
    }

    # Returned as a child-env delta: Invoke-Claude.ps1 applies these to the
    # claude process via ProcessStartInfo, so the parent shell is never
    # mutated and the next pwragent run in the same shell starts clean.
    # Null means "remove the variable from the child env" - an API key in the
    # parent env would otherwise be preferred over the token below.
    $delta = [ordered]@{
        ANTHROPIC_BASE_URL                       = $BaseUrl
        ANTHROPIC_AUTH_TOKEN                     = 'ollama'
        ANTHROPIC_MODEL                          = $Model
        # Background work (titles, summaries, cheap-model paths) goes to the
        # small model, so leaving this unset bills those turns to the API.
        ANTHROPIC_DEFAULT_HAIKU_MODEL            = $Model
        ANTHROPIC_API_KEY                        = $null
        CLAUDE_CODE_MAX_CONTEXT_TOKENS           = "$ContextTokens"
        CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC = '1'
    }

    # An MCP result is allowed 25,000 tokens by default - most of a small
    # window in one careless call. Cap it proportionally, but never override
    # a value the caller already chose in the parent env.
    $mcpCap = if ($env:MAX_MCP_OUTPUT_TOKENS) {
        $env:MAX_MCP_OUTPUT_TOKENS
    } else {
        $capValue = [math]::Max(1024, [int]($ContextTokens / 8))
        $delta.MAX_MCP_OUTPUT_TOKENS = "$capValue"
        "$capValue"
    }

    Write-Verbose "Local model: $Model via $BaseUrl"
    Write-Verbose "Context window $ContextTokens tokens ($windowSource), MCP result cap $mcpCap."
    return $delta
}
