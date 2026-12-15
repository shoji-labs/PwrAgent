---
name: sshd-setup
description: "Read before setting up a machine so a Pwsh MCP session can run there over ssh (Register-PwshSessionMcp -ComputerName, mcp__Pwsh_<host>__Exec), either on port 22 (the OpenSSH service, session 0) or on port 23 (the interactive sshd in the logged-on desktop session), whether the target is another machine or this one. Read it also when ssh fails with 'subsystem request failed on channel 0' or 'exec request failed on channel 0', or when a GUI app started over ssh never appears. Covers Set-SshdPowerShellSubsystem.ps1 and Install-InteractiveSshd.ps1, which ship in PwrAgent\\Scripts."
---

# Setting up ssh for Pwsh MCP sessions: port 22 and port 23

`Register-PwshSessionMcp -ComputerName <host>` registers a Pwsh MCP server named
`Pwsh_<host>` whose runspace is a pwsh SSH remoting session (see **pwsh-session-mcp**). That
works only if the target's sshd has the `powershell` subsystem. A Windows machine can run two
sshd instances, and each gives a different kind of session:

| Mode | sshd | Runspace runs in | Use for | Setup script |
|---|---|---|---|---|
| 22 | The OpenSSH service, as SYSTEM | Session 0. No desktop, no mapped drives, packaged apps fail | Headless work: builds, files, tests. Up whenever the machine is up | `Set-SshdPowerShellSubsystem.ps1` |
| 23 | A scheduled task that runs as the user | The user's desktop session, elevated | GUI and packaged apps, mapped drives, interactive-logon APIs | `Install-InteractiveSshd.ps1` |

Register a machine that needs both as two servers, for example `host1` and `host1_ui`. Each
server gets its own tool names and permissions. Default to the port 22 server, and use `_ui`
only when the work needs the desktop. Port 23 is also the fix when port 22 refuses commands
with `exec request failed on channel 0`.

```powershell
$scripts = Join-Path (Get-Module PwrAgent -ListAvailable | Select-Object -First 1).ModuleBase 'Scripts'
```

Both scripts work in two ways:

- **Remote:** `-ComputerName host1, host2` copies the script to each target over plain
  `ssh <host>` on port 22 and runs it there. It is a network call, so run it with
  `Exec background=true`.
- **Local:** without `-ComputerName`, the script changes this machine. Run it in an elevated
  pwsh on the machine itself. Do not use the Pwsh MCP session for this, because it runs at
  Medium integrity.

Both scripts need elevation: the port 22 script to edit the service config, the port 23 script
to open the firewall port. An administrator's ssh session is already elevated.

## Mode 22: the OpenSSH service

### Prerequisite: the service

The script edits the service; it does not install it. Install it once, from an elevated prompt
on the machine itself:

```powershell
Add-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0
Set-Service sshd -StartupType Automatic
Start-Service sshd
```

For an administrator, the service reads keys from
`C:\ProgramData\ssh\administrators_authorized_keys`, not from `~/.ssh/authorized_keys`. That
file must be readable only by SYSTEM and Administrators.

### Add the subsystem

```powershell
& "$scripts\Set-SshdPowerShellSubsystem.ps1" -ComputerName host1 -Verbose   # remote
& "$scripts\Set-SshdPowerShellSubsystem.ps1" -Verbose                       # local, elevated
```

The script writes `Subsystem powershell <8.3 pwsh path> -sshs -NoLogo -NoProfile` beside the
`sftp` line, because a line placed after a `Match` block would belong to that block. It checks
the config with `sshd -t` and restores the backup if the check fails. It then restarts the
service from a one-shot SYSTEM task a few seconds later. Re-running it is safe: a correct line
is left alone, and a stale pwsh path is rewritten.

- **The restart drops the ssh connection the remote run used.** That is expected; reconnect
  after about 5 seconds.
- **Re-run it after pwsh updates.** A Store install puts its version in the path, so the line
  goes stale.
- **Default shell.** Do not point `HKLM:\SOFTWARE\OpenSSH\DefaultShell` at a version-stamped
  Store pwsh path, because every Store update breaks it. Use
  `C:\Program Files\PowerShell\7\pwsh.exe`, or remove the value.

### Register the MCP server

```powershell
Register-PwshSessionMcp -ComputerName host1      # tools: mcp__Pwsh_host1__Exec
```

Restart the Claude session afterwards: a newly registered server's tools do not exist until
then. The same subsystem also serves `New-PSSession -HostName host1` in scripts.

## Mode 23: the interactive sshd

### Install

```powershell
# Remote: copies the script and your public key to the target, which must answer on port 22
& "$scripts\Install-InteractiveSshd.ps1" -ComputerName host1 -Verbose

# Local: elevated pwsh on the target, while the user is logged on at the desktop
& "$scripts\Install-InteractiveSshd.ps1" -PublicKeyPath <client .pub> -Verbose
```

The script registers a hidden scheduled task, `InteractiveSshd`, that starts at the user's
logon in their session with `RunLevel Highest`. The task runs
`conhost --headless sshd.exe -D -f $env:LOCALAPPDATA\InteractiveSshd\sshd_config`. The script
also:

- generates a host key in that folder
- opens the firewall rule `InteractiveSshd-TCP-23`
- adds `-PublicKeyPath` to that user's `~/.ssh/authorized_keys` and sets the ACLs sshd requires
- writes the `powershell` subsystem into its own config, so mode 23 needs no separate subsystem
  step

Re-running it replaces the task and restarts this sshd. `-Port` picks a port other than 23, and
`-TargetUser` installs for another logged-on account.

- **Key authentication only.** This sshd runs as the user, so it can only log in that user and
  only by public key. Authorize the key of the client that will connect. In a local run the
  default key is the target's own `id_ed25519.pub`, which only works if the client uses the
  same key.
- **It listens only while the user is logged on.** After a reboot nothing listens on port 23
  until someone logs on at the desktop, so the `_ui` MCP server fails until then.
- **A remote install needs port 22 to work first.** If port 22 is broken, install locally on the
  target.
- **`Listening: False` can come too early.** The script waits only 10 seconds for the bind.
  Check `Get-NetTCPConnection -LocalPort 23 -State Listen`, or run `ssh -p 23 <host> hostname`,
  before you start debugging.

### Register the MCP server

Give the port its own alias in `~/.ssh/config`, so that `Register-PwshSessionMcp` takes the
port from the alias and the server is named after it:

```
Host host1_ui
    HostName host1.example.net
    Port 23
    ForwardAgent no
```

```powershell
Register-PwshSessionMcp -ComputerName host1_ui   # tools: mcp__Pwsh_host1_ui__Exec
```

Agent forwarding fails against this sshd, so leave it off; use `ssh -a` for a host with no
alias. Use `-Port`, `-UserName` and `-KeyFilePath` only when the host has no `~/.ssh/config`
entry.

## Verifying

```powershell
ssh host1 hostname                                                 # port 22 answers
ssh -a host1_ui 'Get-Process -Id $PID | Select-Object SessionId'   # 1 or more, never 0
```

Then, after restarting Claude, call `mcp__Pwsh_<host>__State`. It connects on the first call,
so a broken setup shows up there with ssh's own error message.

On the target:

```powershell
Get-ScheduledTask InteractiveSshd | Select-Object State
Get-NetTCPConnection -LocalPort 22, 23 -State Listen
Get-Content "$env:LOCALAPPDATA\InteractiveSshd\sshd.log" -Tail 30   # port 23
Get-Content C:\ProgramData\ssh\logs\sshd.log -Tail 30               # port 22
```

If a working key suddenly gets `Permission denied` on port 22, search the service log for
`not allowed|invalid user`. If every port times out (22, 23, 3389 and 445), the machine is
asleep or cannot be reached from where you are, so sshd is not the problem.

macOS has only mode 22. To add the subsystem, run
`'Subsystem powershell /opt/homebrew/bin/pwsh -sshs -NoLogo -NoProfile' | sudo tee /etc/ssh/sshd_config.d/200-powershell.conf`
and then `sudo launchctl kickstart -k system/com.openssh.sshd`. A person has to run this,
because it prompts for the sudo password.
