function Invoke-JsFunction {
    <#
    .SYNOPSIS
        Calls a function the JavaScript REPL exposed with pwsh.expose and returns its result.
    .DESCRIPTION
        Writes the request into the JsPwshBridge channel directory and waits for the reply the REPL's
        pwsh.pump() writes beside it. Works in the session and in background jobs. Arguments and the
        result cross as JSON copies.
    .EXAMPLE
        Invoke-JsFunction add 2, 3

    .LINK
        https://shoji-labs.github.io/docs/pwragent/invoke-jsfunction
    #>
    [CmdletBinding(HelpUri = 'https://shoji-labs.github.io/docs/pwragent/invoke-jsfunction')]
    param(
        [Parameter(Mandatory, Position = 0)]
        [string] $Name,
        [Parameter(Position = 1)]
        [object[]] $ArgumentList = @(),
        [int] $TimeoutSeconds = 30,
        [int] $Depth = 6
    )

    $channelDirectory = [AppDomain]::CurrentDomain.GetData('JsPwshBridge.channel')
    if (-not $channelDirectory) {
        throw 'No JavaScript pump has been started in this process: await pwsh.pump() in the REPL first.'
    }
    $requestId = [guid]::NewGuid().ToString('n')
    $requestPath = Join-Path $channelDirectory "req-$requestId.json"
    $replyPath = Join-Path $channelDirectory "rep-$requestId.json"
    $pendingPath = "$requestPath.tmp"
    ConvertTo-Json -InputObject @{ id = $requestId; name = $Name; args = $ArgumentList } -Depth $Depth -Compress |
        Set-Content -LiteralPath $pendingPath -Encoding utf8NoBOM
    # Renamed into place so the pump never reads a half-written request.
    Move-Item -LiteralPath $pendingPath -Destination $requestPath

    $deadline = [datetime]::UtcNow.AddSeconds($TimeoutSeconds)
    $reply = $null
    try {
        while ($null -eq $reply) {
            if ([datetime]::UtcNow -gt $deadline) {
                throw "JavaScript did not answer '$Name' within $TimeoutSeconds s. Is pwsh.pump() still running in the REPL?"
            }
            if (Test-Path -LiteralPath $replyPath) {
                # A reply still being written does not parse yet; the next pass reads it whole.
                $reply = try { Get-Content -LiteralPath $replyPath -Raw | ConvertFrom-Json } catch { $null }
            }
            # 10 ms between checks: well under the pump's own 40 ms polling interval.
            if ($null -eq $reply) { [System.Threading.Thread]::Sleep(10) }
        }
    }
    finally {
        Remove-Item -LiteralPath $requestPath, $replyPath -ErrorAction Ignore
    }
    if ($reply.error) { throw "JavaScript: $($reply.error)" }
    return $reply.value
}
