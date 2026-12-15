function Write-Diag {
    # The ONLY way to emit a diagnostic from this file. The verbose and
    # warning cmdlets are unusable here: pwsh's -File host renders both
    # streams on STDOUT, so running the server with -Verbose corrupts
    # the JSON-RPC stream and the client drops the connection. Measured,
    # not assumed - the verbose banner arrived on stdout while stderr
    # stayed empty. Diagnostics bypass the PowerShell streams entirely.
    param(
        [Parameter(Mandatory)][string]$Message,
        [ValidateSet('VERBOSE', 'WARN')][string]$Level = 'VERBOSE'
    )
    if ($Level -eq 'VERBOSE' -and $VerbosePreference -ne 'Continue') { return }
    [Console]::Error.WriteLine("$Level`: $Message")
    [Console]::Error.Flush()
}

function Write-Frame {
    # Sole writer to the protocol stream. Every diagnostic goes through Write-Diag, which writes to stderr
    # directly. The stream is the process's original stdout, captured before Console.Out was pointed at
    # stderr (see Start-PwshSessionMcpServer), so text some other component writes to Console.Out cannot
    # land between frames.
    param([Parameter(Mandatory)][hashtable]$Message)
    $json = $Message | ConvertTo-Json -Depth 24 -Compress
    # The watchdog writes too, from its own thread, so frames are written under the lock.
    [System.Threading.Monitor]::Enter($script:FrameLock)
    try { $script:FrameWriter.WriteLine($json) } finally { [System.Threading.Monitor]::Exit($script:FrameLock) }
}

function Send-Result {
    param($Id, [Parameter(Mandatory)]$Result)
    Write-Frame -Message @{ jsonrpc = '2.0'; id = $Id; result = $Result }
}

function Open-RequestInput {
    # Returns a reader on the original stdin (the protocol pipe) and points the process's stdin handle at an
    # inheritable NUL. A native command run in the session inherits the process's std handles; holding the
    # protocol pipe, it waits behind the request reader's pending read (Git for Windows probes stdin at
    # start, so every git command hung). The same split the server already makes for stdout.
    $reader = [System.IO.StreamReader]::new([Console]::OpenStandardInput(), [System.Text.UTF8Encoding]::new($false))
    if ($IsWindows) {
        if (-not ('PwrAgent.StdHandle' -as [type])) {
            Add-Type -Namespace PwrAgent -Name StdHandle -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("kernel32.dll", SetLastError = true)]
public static extern bool SetStdHandle(int nStdHandle, System.IntPtr hHandle);
[System.Runtime.InteropServices.DllImport("kernel32.dll", SetLastError = true)]
public static extern bool SetHandleInformation(System.IntPtr hObject, int dwMask, int dwFlags);
'@
        }
        $script:NulInput = [System.IO.File]::Open('NUL', 'Open', 'Read', 'ReadWrite')
        $handle = $script:NulInput.SafeFileHandle.DangerousGetHandle()
        $inherit = 1
        if (-not [PwrAgent.StdHandle]::SetHandleInformation($handle, $inherit, $inherit) -or
            -not [PwrAgent.StdHandle]::SetStdHandle(-10, $handle)) {
            Write-Diag -Level WARN 'Could not point stdin at NUL; native commands may hang on the protocol pipe.'
        }
    }
    $reader
}

function Send-Progress {
    <#
        Tell the client what this call is running, while it runs.

        A client that asks for progress puts a token in the request's
        _meta; without one there is nothing to answer and this is a
        no-op. The alternative - a PreToolUse hook - was measured at 31
        to 37 seconds per call and only renders after the call finishes,
        so it answers the wrong question at an unacceptable price.

        Safe when unsupported: the protocol requires a client to ignore
        notifications it does not recognise.
    #>
    param($Token, [string]$Message, [double]$Progress = 0)

    if ($null -eq $Token) { return }
    # Rendered output is full of blank lines - every Format-Table emits
    # them - and a blank status line reports nothing. Skip rather than
    # fail: a mandatory Message turned each one into a binding error
    # that aborted the call.
    if ([string]::IsNullOrWhiteSpace($Message)) { return }
    Write-Frame -Message @{
        jsonrpc = '2.0'
        method  = 'notifications/progress'
        params  = @{ progressToken = $Token; progress = $Progress; message = $Message }
    }
}

function Format-ProgressLine {
    # A status line, not a transcript: one line, trimmed, bounded. A
    # progress message replaces the one before it on screen, so a long
    # or multi-line string just makes it unreadable.
    param([string]$Text)

    $line = ($Text -replace '\s+', ' ').Trim()
    if ($line.Length -gt 110) { $line = $line.Substring(0, 110).TrimEnd() + ' ...' }
    return $line
}

function Get-CodeSummary {
    # One line: the first real statement and a count of the rest.
    # Comments and blank lines are not the signal.
    param([string]$Code)

    $statements = @($Code -split "`r?`n" |
        Where-Object { $_.Trim() -and $_.Trim() -notmatch '^#' } |
        ForEach-Object { $_.Trim() })

    $first = if ($statements) { $statements[0] } else { $Code.Trim() }
    if ($first.Length -gt 110) { $first = $first.Substring(0, 110).TrimEnd() + ' ...' }

    $more = [math]::Max(0, $statements.Count - 1)
    if ($more -gt 0) { "$first  (+$more lines)" } else { $first }
}

function Send-Failure {
    param($Id, [int]$Code = -32603, [string]$Message = 'Internal error')
    Write-Frame -Message @{
        jsonrpc = '2.0'; id = $Id
        error   = @{ code = $Code; message = $Message }
    }
}
