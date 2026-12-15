<#
    PreToolUse hook for mcp__Pwsh__Exec: show the user the code about to run.

    Claude Code renders an MCP call as "Calling Pwsh..." and never shows its
    input, so routing every command through the session makes the terminal go
    blind - the built-in shell tool at least printed the command. A hook's
    systemMessage is documented as a message shown to the user, so the code is
    echoed there and the user keeps seeing what the agent is doing.

    Decides nothing: no permissionDecision is emitted, so permission handling is
    exactly as it would have been.

    No param block and no CmdletBinding: the payload arrives on stdin, and an
    advanced function rejects piped input outright.

    STDIN IS READ WITH A DEADLINE. The caller does not close the pipe, so
    $input or ReadToEnd() waits for an EOF that never arrives and the hook sits
    there until Claude Code times it out - measured at over 30 seconds against
    0.4 for the work itself. Reading a line at a time and stopping as soon as
    the JSON parses bounds it to milliseconds.
#>

$deadlineMs = 400
$watch = [System.Diagnostics.Stopwatch]::StartNew()
$buffer = [System.Text.StringBuilder]::new()
$payload = $null

while ($watch.ElapsedMilliseconds -lt $deadlineMs) {
    $remaining = [int]($deadlineMs - $watch.ElapsedMilliseconds)
    if ($remaining -le 0) { break }

    $read = [Console]::In.ReadLineAsync()
    if (-not $read.Wait($remaining)) { break }
    if ($null -eq $read.Result) { break }

    $null = $buffer.Append($read.Result)
    try {
        $payload = $buffer.ToString() | ConvertFrom-Json
        break
    } catch {
        # Not a complete JSON document yet; keep appending until it is.
    }
}

if (-not $payload) { exit 0 }

$code = [string]$payload.tool_input.code
if ([string]::IsNullOrWhiteSpace($code)) { exit 0 }

# ONE LINE. The signal is which command is running, not the whole script: the
# full text is noise, and Claude Code repeats its own prefix on every line of
# it. Comments and blank lines are dropped, the first real statement is shown,
# and the rest is a count.
$statements = @($code -split "`r?`n" |
    Where-Object { $_.Trim() -and $_.Trim() -notmatch '^#' } |
    ForEach-Object { $_.Trim() })

$first = if ($statements) { $statements[0] } else { $code.Trim() }

$limit = 110
if ($first.Length -gt $limit) { $first = $first.Substring(0, $limit).TrimEnd() + ' ...' }

$more = [math]::Max(0, $statements.Count - 1)
$summary = if ($more -gt 0) { "$first  (+$more lines)" } else { $first }

# No header of our own: Claude Code already prefixes the line with
# "PreToolUse:mcp__Pwsh__Exec says:", so anything added here is said twice.
@{ systemMessage = $summary } | ConvertTo-Json -Depth 3 -Compress
exit 0
