function Get-WindowsTerminalCommand {
    <#
    .SYNOPSIS
        The wt.exe of the Windows Terminal this shell runs in, or nothing when it runs somewhere else.
    .DESCRIPTION
        Stable, Preview and Canary each install a wt.exe, and the plain 'wt' alias reaches only one of
        them, so the terminal hosting this shell is found among its parent processes and the wt.exe is
        the one that belongs to it: its package's own execution alias, or the one beside it when the
        terminal is not installed as a package.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $ancestor = Get-Process -Id $PID
    # 10 levels: a terminal is a few shells up at most, and the walk must end if the chain does not.
    for ($level = 0; $level -lt 10 -and $ancestor -and $ancestor.ProcessName -ne 'WindowsTerminal'; $level++) {
        $ancestor = $ancestor.Parent
    }
    if (-not $ancestor -or $ancestor.ProcessName -ne 'WindowsTerminal') {
        Write-Verbose 'This shell is not hosted by Windows Terminal.'
        return
    }

    $installDirectory = Split-Path -Parent $ancestor.Path
    # A package directory is <Name>_<Version>_<Architecture>__<PublisherId>, and its alias directory is
    # <Name>_<PublisherId>.
    $packageParts = (Split-Path -Leaf $installDirectory) -split '_'
    if ($packageParts.Count -eq 5) {
        $aliasDirectory = Join-Path (Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps') "$($packageParts[0])_$($packageParts[4])"
        $alias = Join-Path $aliasDirectory 'wt.exe'
        if (Test-Path -LiteralPath $alias) { return $alias }
    }
    $beside = Join-Path $installDirectory 'wt.exe'
    if (Test-Path -LiteralPath $beside) { return $beside }
    Write-Verbose "No wt.exe found for the terminal at $installDirectory."
}

function Get-TmuxCommand {
    # tmux, or on Windows the tmux alias PwrTmux defines for wmux. An alias is followed to what it
    # runs, so the caller can tell a program from a PowerShell wrapper.
    $command = Get-Command tmux -ErrorAction Ignore | Select-Object -First 1
    if ($command.CommandType -eq 'Alias') { $command = $command.ResolvedCommand }
    $command
}

function Start-TerminalProgram {
    # Starts a terminal program with its arguments passed whole: Start-Process -ArgumentList would
    # re-split the one that holds the command.
    param([Parameter(Mandatory)][string]$FilePath, [string[]]$ArgumentList)

    $start = [System.Diagnostics.ProcessStartInfo]::new($FilePath)
    foreach ($argument in $ArgumentList) { $start.ArgumentList.Add($argument) }
    $start.UseShellExecute = $false
    $null = [System.Diagnostics.Process]::Start($start)
}

function Start-AttachedTerminal {
    <#
    .SYNOPSIS
        Opens a second terminal that enters the Pwsh MCP session of the claude being started.
    .DESCRIPTION
        Splits the window this shell runs in down the middle, the new pane on the right, where the
        terminal can split:
        - inside tmux, on any system (on Windows, wmux through PwrTmux's tmux alias);
        - Windows Terminal;
        - iTerm.
        Elsewhere it opens a new window: a console window on Windows, a Terminal window on macOS,
        and on Linux a window of $env:TERMINAL, else of the first terminal emulator found.
        When none is found it says which command to run in a terminal by hand.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$AttachId)

    # The id is hexadecimal, so the command holds nothing a shell or AppleScript would need escaped.
    # -NoExit is what gives the entered session a prompt; -ExitOnLeave closes the shell when the
    # session is left.
    $command = "Enter-ClaudePwshSession -AttachId $AttachId -ExitOnLeave"
    $shellLine = "pwsh -NoExit -Command $command"

    # -h puts the new pane beside the current one; -l 50% makes it half of it.
    $multiplexer = Get-TmuxCommand
    if ($env:TMUX -and $multiplexer) {
        $splitArgs = @('split-window', '-h', '-l', '50%') + ($shellLine -split ' ')
        Write-Verbose "Splitting the tmux window with $($multiplexer.Name)."
        if ($multiplexer.CommandType -eq 'Application') { Start-TerminalProgram -FilePath $multiplexer.Source -ArgumentList $splitArgs }
        else { & $multiplexer @splitArgs }
        return
    }

    if ($IsWindows) {
        $windowsTerminal = Get-WindowsTerminalCommand
        if ($windowsTerminal) {
            Write-Verbose "Splitting the Windows Terminal pane with $windowsTerminal."
            # '-w 0' is the window the command is run from; -V splits it side by side, --size 0.5 in
            # half. wt takes what follows as the command line, one word per argument.
            Start-Process -FilePath $windowsTerminal -ArgumentList (@('-w', '0', 'split-pane', '-V', '--size', '0.5') + ($shellLine -split ' '))
            return
        }
        Write-Verbose 'Opening a new console window.'
        Start-Process -FilePath 'pwsh' -ArgumentList '-NoExit', '-Command', $command
        return
    }

    if ($IsMacOS) {
        if ($env:TERM_PROGRAM -eq 'iTerm.app') {
            Write-Verbose 'Splitting the iTerm session.'
            Start-TerminalProgram -FilePath 'osascript' -ArgumentList '-e', "tell application `"iTerm`" to tell current session of current window to split vertically with default profile command `"$shellLine`""
            return
        }
        Write-Verbose 'Opening a Terminal window.'
        Start-TerminalProgram -FilePath 'osascript' -ArgumentList '-e', "tell application `"Terminal`" to do script `"$shellLine`"", '-e', 'tell application "Terminal" to activate'
        return
    }

    # Linux has no one terminal: the user's own choice first, then Debian's alternative, then common ones.
    $emulator = @($env:TERMINAL, 'x-terminal-emulator', 'gnome-terminal', 'konsole', 'xterm') |
        Where-Object { $_ -and (Get-Command $_ -CommandType Application -ErrorAction Ignore) } |
        Select-Object -First 1
    if ($emulator) {
        Write-Verbose "Opening a window of $emulator."
        # gnome-terminal takes the command after '--'; the others after '-e'.
        $separator = if ((Split-Path -Leaf $emulator) -eq 'gnome-terminal') { '--' } else { '-e' }
        Start-TerminalProgram -FilePath $emulator -ArgumentList (@($separator) + ($shellLine -split ' '))
        return
    }
    Write-Warning "No terminal to open was found. In another terminal, run: $command"
}
