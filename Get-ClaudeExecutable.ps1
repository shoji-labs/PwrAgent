function Get-ClaudeExecutable {
    <#
    .SYNOPSIS
        Resolves the claude executable, preferring the managed native install.
    .DESCRIPTION
        Returns claude from a managed install location (~/.local/bin first, then
        ~/.claude/local) when present, regardless of PATH ordering. This keeps the
        native install — which we keep current — winning over an older claude that
        happens to sit earlier on PATH (e.g. a stale Homebrew cask at
        /opt/homebrew/bin/claude). Falls back to the first claude on PATH only when
        no managed install exists.

        An explicit -Path short-circuits detection: it is used verbatim after a
        Test-Path check, and its parent is prepended to PATH so child processes
        resolve the same claude. This is the hook for testing a specific build
        (e.g. a vendor build of Claude Code installed under Program Files) without
        touching PATH or the managed install locations.
    #>
    [CmdletBinding()]
    param(
        [string]$Path
    )

    $sep = [System.IO.Path]::PathSeparator
    $onWindows = $IsWindows -or $env:OS -eq 'Windows_NT'

    if ($Path) {
        if (-not (Test-Path -LiteralPath $Path)) {
            throw "Claude executable override does not exist: $Path"
        }
        $item = Get-Item -LiteralPath $Path
        Write-Verbose "Using claude override: $($item.FullName)"
        $binDir = Split-Path -Parent $item.FullName
        $parts = @($env:PATH -split [regex]::Escape($sep))
        if ($parts[0] -ne $binDir) {
            Write-Verbose "Prepending $binDir to PATH for current session"
            $env:PATH = (@($binDir) + ($parts | Where-Object { $_ -ne $binDir })) -join $sep
        }
        return $item
    }

    # Managed install locations, in priority order. A claude here always wins over
    # a PATH hit, so ~/.local/bin is preferred ahead of /opt/homebrew/bin. On
    # Windows the .exe variant is preferred: the extensionless path is typically a
    # Git/MSYS symlink that CreateProcess cannot launch directly, so `& $file`
    # falls through to ShellExecute and pops a new window (the "Open with" picker
    # or whatever handler is registered for extensionless files).
    $preferred = @(
        if ($onWindows) { Join-Path $HOME '.local/bin/claude.exe' }
        (Join-Path $HOME '.local/bin/claude')
        if ($onWindows) { Join-Path $HOME '.claude/local/claude.exe' }
        (Join-Path $HOME '.claude/local/claude')
    ) | Where-Object { $_ }
    foreach ($c in $preferred) {
        if (Test-Path $c) {
            Write-Verbose "Using managed claude install: $c"
            $binDir = Split-Path -Parent $c
            $parts = @($env:PATH -split [regex]::Escape($sep))
            if ($parts[0] -ne $binDir) {
                # Drop any later occurrence and put the managed bin dir first, so it
                # outranks an earlier claude (e.g. Homebrew) on PATH for child
                # processes too.
                Write-Verbose "Prepending $binDir to PATH for current session"
                $env:PATH = (@($binDir) + ($parts | Where-Object { $_ -ne $binDir })) -join $sep
            }
            return (Get-Item $c)
        }
    }

    # No managed install - fall back to whatever claude is on PATH. On Windows,
    # pick a form CreateProcess can actually launch: npm installs claude.exe,
    # claude.cmd AND claude.ps1 side by side, and the .ps1 is a pwsh-only shim
    # that Start-Process refuses with "%1 is not a valid Win32 application".
    # Drop ExternalScript here for the same reason - we only want things
    # CreateProcess (and the Unix exec path on macOS/Linux) can launch directly.
    $candidates = Get-Command claude -CommandType Application -ErrorAction SilentlyContinue
    if ($onWindows) {
        $launchable = @('.exe', '.cmd', '.bat', '.com')
        $exe = $candidates | Where-Object { $launchable -contains ([IO.Path]::GetExtension($_.Source).ToLower()) } |
            Select-Object -First 1
    } else {
        $exe = $candidates | Select-Object -First 1
    }
    if ($exe) {
        # A .cmd shim is launchable but not safe: cmd.exe ends the command line
        # at the first newline, so a multi-line argument arrives as its first
        # line only and nothing reports it. The core directives reached claude
        # as their heading alone that way. Launch the exe the npm shim
        # dispatches to instead.
        if ($onWindows -and [IO.Path]::GetExtension($exe.Source) -in '.cmd', '.bat') {
            $shimTarget = Join-Path (Split-Path -Parent $exe.Source) 'node_modules' '@anthropic-ai' 'claude-code' 'bin' 'claude.exe'
            if (Test-Path -LiteralPath $shimTarget) {
                Write-Verbose "Using the exe behind the npm shim $($exe.Source): ${shimTarget}"
                return (Get-Item -LiteralPath $shimTarget)
            }
        }
        Write-Verbose "Using claude from PATH: $($exe.Source)"
        return $exe
    }

    Write-Verbose "No claude executable found in managed locations or on PATH."
    return $null
}
