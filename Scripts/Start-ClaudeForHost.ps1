# Launches PwrAgent for a host that spawns claude as a child process and
# drives it over stdio (Happier's HAPPIER_CLAUDE_PATH). Reached through
# claude-host.cmd, because such hosts expect an executable path, not a command
# line.
#
# The startup profile comes from PWRAGENT_HOST_PROFILE, so one shim serves
# every profile and the host chooses per session through its own environment
# settings. Unset means no profile, the same as a bare `claude`.
#
# Every argument is the host's and is forwarded unchanged. No param() block: a
# declared parameter would let pwsh bind one of claude's flags to it.
#
# The host reads NDJSON from this process's stdout, so nothing PowerShell
# writes may land there. claude inherits the real handles (see
# $script:hostDrivesStdio in Invoke-Claude.ps1), and every PowerShell stream
# except errors is discarded. Errors stay on stderr, where the host logs them.

$claudeParams = @{}
if ($env:PWRAGENT_HOST_PROFILE) { $claudeParams.ClaudeProfile = $env:PWRAGENT_HOST_PROFILE }

Invoke-Claude @claudeParams @args 3>$null 4>$null 5>$null 6>$null | Out-Null
exit $LASTEXITCODE
