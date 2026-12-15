function Get-ContainerRuntime {
    <#
        .SYNOPSIS
        Resolve the container CLI for this platform.

        .DESCRIPTION
        wslc on Windows - Microsoft's WSL Container CLI, which ships in the WSL
        install directory and is not always on PATH - and docker everywhere
        else. The two share the same verbs (start, stop, list, inspect), so a
        caller needs nothing but the executable.
    #>
    [CmdletBinding()]
    param()

    $onWindows = $IsWindows -or $env:OS -eq 'Windows_NT'
    $names = if ($onWindows) { @('wslc', 'docker') } else { @('docker', 'podman') }

    foreach ($name in $names) {
        $cmd = Get-Command $name -CommandType Application -ErrorAction Ignore | Select-Object -First 1
        if ($cmd) {
            Write-Verbose "Container runtime: $($cmd.Source)"
            return $cmd.Source
        }
    }

    if ($onWindows) {
        # wslc is installed beside wsl.exe rather than on PATH on some builds.
        $wslcPath = Join-Path $env:ProgramFiles 'WSL\wslc.exe'
        if (Test-Path -LiteralPath $wslcPath) {
            Write-Verbose "Container runtime: $wslcPath"
            return $wslcPath
        }
    }

    return $null
}

function Start-OllamaContainer {
    <#
        .SYNOPSIS
        Start the ollama container and wait for its API to answer.

        .DESCRIPTION
        Called when the endpoint is unreachable, so that a stopped container is
        a delay rather than a failed session. Returns $true once the API
        answers, $false if it could not be started - the caller decides whether
        that is fatal.

        Only ever used for an endpoint on this machine. A server on another host
        has to be started on that host.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$BaseUrl,
        [string]$Container = 'ollama',
        [int]$TimeoutSeconds = 60
    )

    $runtime = Get-ContainerRuntime
    if (-not $runtime) {
        Write-Warning "No container runtime found. Install Docker, or WSL with containers on Windows."
        return $false
    }

    Write-Verbose "Starting container '$Container' with $runtime."
    $output = & $runtime start $Container 2>&1
    if ($LASTEXITCODE -ne 0) {
        Write-Warning "Could not start container '$Container': $($output -join ' ')"
        return $false
    }

    # Starting is asynchronous and the model server needs a moment to bind, so
    # poll the API rather than assuming the container being up means ready.
    $deadline = [datetime]::UtcNow.AddSeconds($TimeoutSeconds)
    while ([datetime]::UtcNow -lt $deadline) {
        try {
            $null = Invoke-RestMethod "$BaseUrl/api/tags" -TimeoutSec 5
            Write-Verbose "Container '$Container' is answering at $BaseUrl."
            return $true
        } catch {
            Start-Sleep -Milliseconds 500
        }
    }

    Write-Warning "Container '$Container' started but $BaseUrl did not answer within ${TimeoutSeconds}s."
    return $false
}
