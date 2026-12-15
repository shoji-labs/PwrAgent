<#
    Dot-sourced by Enter-ClaudePwshSession into the runspace a terminal gets when it attaches to the
    server process. That runspace is new: it shares the process with the agent's session (environment
    variables, loaded assemblies) but not its variables, functions, modules or location. This script
    gives it what an interactive shell has - $PROFILE and the profiles the session sourced - and the
    commands that reach the agent: Invoke-ClaudePwshSession (ics) runs code in the agent's runspace,
    Start-Thinking (hey) sends it a message and returns its answer.

    Every name this script leaves behind is deliberate; its own variables are removed at the end.
#>
param(
    [switch]$NoProfile,

    # The session's name, shown above the prompt and as the console title.
    [string]$Title
)

function Invoke-ClaudePwshSession {
    <#
    .SYNOPSIS
        Runs a script block in the agent's session runspace and returns its live objects.
    .DESCRIPTION
        The block runs where the agent's Exec calls run, dot-sourced, so it sees the agent's variables
        and an assignment in it stays in the session. It waits its turn behind a running Exec call, and
        the agent's calls wait behind it. Variables of this terminal are not visible inside the block.
    .EXAMPLE
        ics { $PwrOut1 }
    .EXAMPLE
        $jobs = ics { Get-PwrAgentJobs }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0)][scriptblock]$ScriptBlock,

        # How long to wait for the agent's running call to finish.
        [int]$WaitSeconds = 30
    )

    $attach = [AppDomain]::CurrentDomain.GetData('PwrAgent.PwshSession')
    if (-not $attach) {
        Write-Error 'This process has no published Pwsh MCP session.'
        return
    }
    # Short waits in a loop rather than one long one, so Ctrl+C is honoured while queued.
    $queued = [System.Diagnostics.Stopwatch]::StartNew()
    while (-not $attach.Gate.Wait(200)) {
        if ($queued.Elapsed.TotalSeconds -ge $WaitSeconds) {
            Write-Error "The agent's call is still running after ${WaitSeconds} s; nothing was run."
            return
        }
    }
    $shell = [powershell]::Create()
    try {
        $shell.Runspace = $attach.Runspace
        $null = $shell.AddScript(". { $ScriptBlock }")
        $pending = $shell.BeginInvoke()
        while (-not $pending.AsyncWaitHandle.WaitOne(200)) { }
        $shell.EndInvoke($pending)
        foreach ($record in $shell.Streams.Error) { Write-Error -ErrorRecord $record }
        foreach ($record in $shell.Streams.Warning) { Write-Warning $record.Message }
        foreach ($record in $shell.Streams.Information) { Write-Host $record }
    } finally {
        if ($shell.InvocationStateInfo.State -eq 'Running') { $shell.Stop() }
        $shell.Dispose()
        $null = $attach.Gate.Release()
    }
}

function Read-ThinkingMessage {
    # The host reads each line as typed, so nothing in it is parsed as PowerShell. Every line gets a
    # prompt of its own: without one, the wait for the empty line that sends looks like a hang.
    Write-Host 'Type the message. An empty line sends it; Ctrl+C cancels.'
    $lines = [System.Collections.Generic.List[string]]::new()
    while ($true) {
        $Host.UI.Write('> ')
        $line = $Host.UI.ReadLine()
        if (-not $line) { break }
        $lines.Add($line)
    }
    $lines -join [Environment]::NewLine
}

function Start-Thinking {
    <#
    .SYNOPSIS
        Sends the agent a message and returns its answer.
    .DESCRIPTION
        In a session started with 'claude -AttachTerminal' the agent listens for messages and gets
        this one at once. In any other session it is added to the result of the agent's next Pwsh
        tool call, and an idle agent does not see it until then.

        The command returns at once with a job whose output is the answer: the answer is shown above
        the next prompt when it arrives, and Receive-Job collects it. With -Wait the command waits
        instead and returns the answer itself; Ctrl+C stops the wait. While it waits it shows when
        the agent has read the message, what the agent runs in the session after that, and anything
        the agent reports on the way.

        Words typed after the command are the message, but PowerShell parses them first: commas,
        parentheses, quotes and $ need quoting. Run the command with no message to type a long one
        freely instead, over as many lines as it takes; an empty line sends it.
    .EXAMPLE
        hey which variable holds the sweep
    .EXAMPLE
        hey
        Types the message at a prompt of its own, with no quoting.
    .EXAMPLE
        $answer = hey check the build log and say what failed
        Receive-Job $answer -Wait
    .EXAMPLE
        hey -Wait which branch is this
    #>
    [CmdletBinding()]
    [OutputType('PwrAgent.ThinkingJob', 'System.String')]
    param(
        [Parameter(Position = 0, ValueFromRemainingArguments)][string[]]$Message,

        # Wait for the answer and return it, instead of returning the job that will hold it.
        [switch]$Wait
    )

    $attach = [AppDomain]::CurrentDomain.GetData('PwrAgent.PwshSession')
    if (-not $attach) {
        Write-Error 'This process has no published Pwsh MCP session.'
        return
    }
    # Compiled on the first message, not when the terminal attaches: it costs a moment once per process.
    if (-not ('PwrAgent.ThinkingJob' -as [type])) { Add-Type -Path (Join-Path $PSScriptRoot 'ThinkingJob.cs') }

    $text = $Message -join ' '
    if (-not $text) { $text = Read-ThinkingMessage }
    if (-not $text) {
        Write-Warning 'No message; nothing was sent.'
        return
    }

    # The number is how the agent says which message it answers: Send-TerminalMessage -ReplyTo <n>.
    [System.Threading.Monitor]::Enter($attach.MessageNumber)
    try { $number = ++$attach.MessageNumber.Last } finally { [System.Threading.Monitor]::Exit($attach.MessageNumber) }
    $answer = [System.Threading.Tasks.TaskCompletionSource[string]]::new()
    $job = [PwrAgent.ThinkingJob]::new("Thinking$number", $text, $answer.Task)
    $waiting = @{
        Answer   = $answer
        Runspace = [runspace]::DefaultRunspace
        # Set by the server when the agent has been given the message.
        Read     = $false
        # What the agent reports, and what it runs, while this terminal waits.
        Progress = [System.Collections.Concurrent.ConcurrentQueue[string]]::new()
    }
    # Nobody is watching a job, so its answer is also shown above the next prompt.
    if (-not $Wait) { $waiting.Outbox = $attach.Terminals[[runspace]::DefaultRunspace.InstanceId].Outbox }
    $attach.AwaitingAnswer[$number] = $waiting
    $attach.Inbox.Enqueue(@{ Number = $number; Text = $text })

    if (-not $Wait) {
        # Listed by Get-Job and removed with Remove-Job, like any job.
        $PSCmdlet.JobRepository.Add($job)
        return $job
    }
    Write-Host "Sent as #$number. Waiting for the answer; Ctrl+C stops waiting."
    # In short steps, which is what lets Ctrl+C end the wait and shows progress as it comes.
    $update = $null
    do {
        $answered = $job.Finished.WaitOne(200)
        while ($waiting.Progress.TryDequeue([ref]$update)) { Write-Host "  $update" -ForegroundColor DarkGray }
    } until ($answered)
    Receive-Job -Job $job
}

Set-Alias -Name ics -Value Invoke-ClaudePwshSession -Scope Global
Set-Alias -Name hey -Value Start-Thinking -Scope Global

$__pwrAgentAttach = [AppDomain]::CurrentDomain.GetData('PwrAgent.PwshSession')

# Where Send-TerminalMessage, run by the agent, leaves what this terminal's next prompt shows.
$__pwrAgentAttach.Terminals[[runspace]::DefaultRunspace.InstanceId] = @{
    Runspace = [runspace]::DefaultRunspace
    Outbox   = [System.Collections.Concurrent.ConcurrentQueue[string]]::new()
}

if ($__pwrAgentAttach.ProfilePaths) {
    # $PROFILE is set by a host, and this runspace's host is the remoting one, which sets none.
    $__pwrAgentProfile = [string]$__pwrAgentAttach.ProfilePaths.CurrentUserCurrentHost
    foreach ($__pwrAgentProfileName in $__pwrAgentAttach.ProfilePaths.Keys) {
        $__pwrAgentProfile = $__pwrAgentProfile | Add-Member -NotePropertyName $__pwrAgentProfileName -NotePropertyValue $__pwrAgentAttach.ProfilePaths[$__pwrAgentProfileName] -PassThru
    }
    $global:PROFILE = $__pwrAgentProfile
}

if (-not $NoProfile) {
    foreach ($__pwrAgentProfile in $__pwrAgentAttach.ProfilesSourced) {
        if (Test-Path -LiteralPath $__pwrAgentProfile) { . $__pwrAgentProfile }
    }
}

# The prompt the profile defined, or pwsh's own, is kept and added to: two glyphs in it mark the
# agent's session and where its model runs, what the agent sent since the last prompt is shown above it, and the console title
# is the session's name. The one name this leaves in the global scope is what the prompt needs each time.
# Two glyphs in the prompt: a robot says this is the agent's session, and the one after it where the
# model runs, a cloud for one behind the API, a house for one on this machine. From the Nerd Fonts, the
# fonts a prompt theme's own icons come from (U+F06A9 md-robot, U+F0C2 fa-cloud, U+F015 fa-home); given
# as code points, which keeps this file ASCII.
$global:PwrAgentAttachedPrompt = @{
    Original = $function:prompt
    Title    = $Title
    Marker   = "$([char]::ConvertFromUtf32(0xF06A9)) $(if ($__pwrAgentAttach.LocalModel) { [char]0xF015 } else { [char]0xF0C2 })"
}
function prompt {
    # First, so the original still sees the outcome of the user's last command.
    $original = & $global:PwrAgentAttachedPrompt.Original
    $title = $global:PwrAgentAttachedPrompt.Title
    $terminal = [AppDomain]::CurrentDomain.GetData('PwrAgent.PwshSession').Terminals[[runspace]::DefaultRunspace.InstanceId]
    $message = $null
    while ($terminal.Outbox.TryDequeue([ref]$message)) { Write-Host "[claude] $message" -ForegroundColor Cyan }

    # 27 is ESC. 'ESC [ 36 m' is cyan and 'ESC [ 0 m' ends it.
    $escape = [char]27
    $marker = "${escape}[36m$($global:PwrAgentAttachedPrompt.Marker)${escape}[0m "
    # A two-line prompt opens with a box corner (U+250C) that lines up with the one below it, so the
    # glyph goes after the corner, and after the colour codes and space that follow it. A prompt with
    # no corner gets the glyph in front.
    $corner = [regex]"$([char]0x250C)(?:$escape\[[0-9;]*m)*\s?"
    $found = $corner.Match([string]$original)
    $marked = if ($found.Success) { ([string]$original).Insert($found.Index + $found.Length, $marker) } else { "$marker$original" }
    if (-not $title) { return $marked }
    # 7 is BEL. 'ESC ] 0 ; text BEL' sets the console title; it comes last, after any title the original
    # prompt sets, so it is the one that stays.
    "$marked${escape}]0;$title$([char]7)"
}

# Start where the agent is. Skipped when the agent is in the middle of a call: 5 s is long enough for a
# quick call to finish and short enough not to hold up the prompt.
$__pwrAgentLocation = Invoke-ClaudePwshSession { (Get-Location).Path } -WaitSeconds 5 -ErrorAction SilentlyContinue
if ($__pwrAgentLocation -and (Test-Path -LiteralPath $__pwrAgentLocation)) { Set-Location -LiteralPath $__pwrAgentLocation }

Write-Host @"
Attached to the agent's pwsh session$(if ($Title) { ": $Title" }).
  hey <message>        ask the agent; the answer is shown above your next prompt
  hey -Wait <message>  ask and wait for the answer
  hey                  type a long message over several lines
  ics { <commands> }   run in the agent's own session, with its variables
  exit                 leave
"@ -ForegroundColor DarkGray

Remove-Variable -Name __pwrAgent* -Scope Global -ErrorAction SilentlyContinue
