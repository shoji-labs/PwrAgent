#Requires -Version 7.3
<#
.SYNOPSIS
    Run a second sshd inside the logged-on user's interactive desktop session.
.DESCRIPTION
    The OpenSSH service runs as SYSTEM in session 0, so anything started over
    ssh on port 22 has no desktop: GUI apps never appear, and APIs that need an
    interactive logon (the Store, packaged apps) fail. This script registers a
    scheduled task that starts sshd.exe as the current user whenever that user
    logs on, inside their interactive session, listening on -Port. Processes
    started through `ssh -p 23 <host>` then run on the user's desktop.

    An sshd running as a regular user can only log in that same user, by public
    key, from ~/.ssh/authorized_keys.

    Run it from your local machine. With -ComputerName it copies itself and the
    public key to each remote over ssh and runs there; without it, it installs on
    this machine. By default the task runs as the user it installs for; -TargetUser
    installs it for a different logged-on account, useful when an admin runs it for
    someone else's desktop session. It must be elevated, to open the inbound
    firewall port; an ssh session of an administrator already is. Re-running it
    replaces the task and restarts sshd.
.PARAMETER ComputerName
    One or more machines to install on over ssh. The script copies itself and
    -PublicKeyPath to each and runs itself there. Omit to install locally.
.PARAMETER Port
    TCP port the session sshd listens on.
.PARAMETER PublicKeyPath
    Public key to authorize in the target user's ~/.ssh/authorized_keys.
    Defaults to ~/.ssh/id_ed25519.pub.
.PARAMETER TargetUser
    Account the sshd task runs as, in DOMAIN\user or user form. Defaults to the
    user running the script. Naming another user installs into that user's
    profile and requires that the script run elevated.
.EXAMPLE
    ./Install-InteractiveSshd.ps1 -Verbose
    ssh -p 23 <this-host>
.EXAMPLE
    ./Install-InteractiveSshd.ps1 -ComputerName host1, host2 -Verbose
#>
[CmdletBinding()]
param(
    [string[]]$ComputerName,
    [ValidateRange(1, 65535)]
    [int]$Port = 23,
    [ValidateSet('Highest', 'Limited')]
    [string]$RunLevel = 'Highest',
    [string]$PublicKeyPath = (Join-Path $HOME '.ssh\id_ed25519.pub'),
    [string]$TargetUser
)

$ErrorActionPreference = 'Stop'

# -ComputerName: copy this script and the public key to each machine and run there.
if ($ComputerName) {
    foreach ($machine in $ComputerName) {
        # Relative to the remote home directory, where scp and ssh both start.
        $remoteDir = 'AppData/Local/Temp'
        $remoteScript = "$remoteDir/$(Split-Path -Leaf $PSCommandPath)"
        $remoteKey = "$remoteDir/$(Split-Path -Leaf $PublicKeyPath)"
        Write-Verbose "Copying script and key to ${machine}:$remoteDir."
        scp -q $PSCommandPath $PublicKeyPath (Join-Path $PSScriptRoot 'Hide-SubsystemWindows.ps1') (Join-Path $PSScriptRoot 'SubsystemWindows.cs') "${machine}:$remoteDir/"
        if ($LASTEXITCODE -ne 0) {
            Write-Error "scp to $machine failed (exit $LASTEXITCODE)."
            continue
        }
        $remoteArgs = "-NoProfile -File $remoteScript -Port $Port -RunLevel $RunLevel -PublicKeyPath $remoteKey"
        if ($TargetUser) { $remoteArgs += " -TargetUser $TargetUser" }
        if ($VerbosePreference -eq 'Continue') { $remoteArgs += ' -Verbose' }
        Write-Verbose "Running on ${machine}: pwsh $remoteArgs"
        ssh $machine "pwsh $remoteArgs"
        if ($LASTEXITCODE -ne 0) {
            Write-Error "Install on $machine failed (exit $LASTEXITCODE)."
        }
    }
    return
}

# Port 23 (admin) keeps the original names so an existing install is updated in place.
# Other ports get their own task and state folder, so several sshd can run side by side.
$taskName = if ($Port -eq 23) { 'InteractiveSshd' } else { "InteractiveSshd-$Port" }
$stateName = Join-Path 'InteractiveSshd' "$Port"

# Resolve the account the task will run as (the desktop user), defaulting to the
# user running this script. Installing for another user needs that user's profile
# paths, read from the ProfileList registry by SID.
$runningIdentity = [Security.Principal.WindowsIdentity]::GetCurrent()
if ($TargetUser) {
    $targetSid = ([Security.Principal.NTAccount]$TargetUser).Translate([Security.Principal.SecurityIdentifier])
    $userId = $targetSid.Translate([Security.Principal.NTAccount]).Value
} else {
    $targetSid = $runningIdentity.User
    $userId = $runningIdentity.Name
}
if ($targetSid -eq $runningIdentity.User) {
    $targetHome = $HOME
    $targetLocalAppData = $env:LOCALAPPDATA
} else {
    # ProfileImagePath is the user's profile root (C:\Users\<name>).
    $profileKey = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList\$($targetSid.Value)"
    $targetHome = (Get-ItemProperty $profileKey -Name ProfileImagePath).ProfileImagePath
    $targetLocalAppData = Join-Path $targetHome 'AppData\Local'
}

$stateDir = Join-Path $targetLocalAppData $stateName
$configPath = Join-Path $stateDir 'sshd_config'
$hostKeyPath = Join-Path $stateDir 'ssh_host_ed25519_key'
$pidPath = Join-Path $stateDir 'sshd.pid'
$logPath = Join-Path $stateDir 'sshd.log'

# Imported up front so -Verbose does not list every function they export. These are
# CDXML modules, which ignore -Verbose:$false and follow $VerbosePreference instead.
$savedVerbosePreference = $VerbosePreference
$VerbosePreference = 'SilentlyContinue'
Import-Module NetSecurity, NetTCPIP, ScheduledTasks
$VerbosePreference = $savedVerbosePreference

$sshd = Get-Command sshd.exe -CommandType Application | Select-Object -First 1 -ExpandProperty Source
$sshKeygen = Join-Path (Split-Path $sshd) 'ssh-keygen.exe'
Write-Verbose "Using $sshd for $userId on TCP $Port."

$systemSid = [Security.Principal.SecurityIdentifier]'S-1-5-18'
$administratorsSid = [Security.Principal.SecurityIdentifier]'S-1-5-32-544'

# sshd ignores a host key or authorized_keys file that anyone besides its owner,
# SYSTEM or Administrators can access, including through an inherited entry.
function Protect-SshdPath {
    param([string]$Path, [Security.AccessControl.InheritanceFlags]$Inheritance = 'None')

    Write-Verbose "Restricting $Path to SYSTEM, Administrators and $userId."
    $pathAcl = Get-Acl $Path
    $pathAcl.SetAccessRuleProtection($true, $false)
    foreach ($rule in $pathAcl.GetAccessRules($true, $false, [Security.Principal.SecurityIdentifier])) {
        $null = $pathAcl.RemoveAccessRule($rule)
    }
    foreach ($sid in $systemSid, $administratorsSid, $targetSid) {
        $pathAcl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
            $sid, 'FullControl', $Inheritance, 'None', 'Allow'))
    }
    Set-Acl $Path $pathAcl
}

if (-not (Test-Path $stateDir)) {
    New-Item -ItemType Directory -Path $stateDir | Out-Null
}
# Keep the host key from the folder layout before this one (port 23 kept it in InteractiveSshd,
# the others in InteractiveSshd-<port>), so clients that already trust the machine are not asked
# to re-trust it.
$legacyDir = if ($Port -eq 23) { Join-Path $targetLocalAppData 'InteractiveSshd' } else { Join-Path $targetLocalAppData "InteractiveSshd-$Port" }
$legacyHostKey = Join-Path $legacyDir 'ssh_host_ed25519_key'
if ((Test-Path $legacyHostKey) -and -not (Test-Path (Join-Path $stateDir 'ssh_host_ed25519_key'))) {
    Copy-Item "$legacyHostKey*" $stateDir
}
Protect-SshdPath $stateDir -Inheritance 'ContainerInherit,ObjectInherit'

if (-not (Test-Path $hostKeyPath)) {
    Write-Verbose "Generating host key $hostKeyPath."
    & $sshKeygen -q -t ed25519 -N '' -f $hostKeyPath
    if ($LASTEXITCODE -ne 0) {
        throw "ssh-keygen failed (exit $LASTEXITCODE)."
    }
}

# Forward slashes keep the paths clear of sshd_config's backslash escapes.
$hostKeyConfigPath = $hostKeyPath.Replace('\', '/')
$pidConfigPath = $pidPath.Replace('\', '/')

# pwsh's SSH remoting (New-PSSession -HostName, the Pwsh MCP server's -ComputerName) starts this
# subsystem. The 8.3 short path avoids the space in "Program Files", which sshd_config does not
# take unquoted.
$pwshPath = (Get-Process -Id $PID).Path
# The Store package binary, not the per-user execution alias: sshd cannot start the alias from the
# desktop session. The highest installed version wins; the running pwsh is the fallback.
$storePwsh = Get-AppxPackage Microsoft.PowerShell -ErrorAction Ignore |
    Sort-Object Version -Descending | Select-Object -First 1 |
    ForEach-Object { Join-Path $_.InstallLocation 'pwsh.exe' }
if ($storePwsh -and (Test-Path $storePwsh)) { $pwshPath = $storePwsh }
$pwshConfigPath = (New-Object -ComObject Scripting.FileSystemObject).GetFile($pwshPath).ShortPath.Replace('\', '/')
# No conhost wrapper here: conhost --headless writes terminal escape bytes into the subsystem's
# stdout, which breaks the SSH stream. The subsystem inherits the headless console of the sshd
# task (conhost --headless above), so it does not open a window on the desktop either.
Write-Verbose "Writing $configPath."
Set-Content -Path $configPath -Value @"
Port $Port
HostKey "$hostKeyConfigPath"
PidFile "$pidConfigPath"
AuthorizedKeysFile .ssh/authorized_keys
PubkeyAuthentication yes
PasswordAuthentication no
Subsystem sftp sftp-server.exe
Subsystem powershell $pwshConfigPath -sshs -NoLogo -NoProfile
"@

$authorizedKeys = Join-Path $targetHome '.ssh\authorized_keys'
if (Test-Path $PublicKeyPath) {
    $publicKey = (Get-Content $PublicKeyPath -TotalCount 1).Trim()
    # Key material is base64, so the comparison must be case-sensitive.
    if ((Test-Path $authorizedKeys) -and (Get-Content $authorizedKeys) -ccontains $publicKey) {
        Write-Verbose "$PublicKeyPath is already in $authorizedKeys."
    } else {
        Write-Verbose "Adding $PublicKeyPath to $authorizedKeys."
        New-Item -ItemType Directory -Path (Split-Path $authorizedKeys) -Force | Out-Null
        Add-Content -Path $authorizedKeys -Value $publicKey
    }
} else {
    Write-Warning "Public key $PublicKeyPath not found; nothing added to $authorizedKeys."
}
if (Test-Path $authorizedKeys) {
    Protect-SshdPath $authorizedKeys
} else {
    Write-Warning "$authorizedKeys does not exist; TCP $Port only accepts keys listed there."
}

$isElevated = [Security.Principal.WindowsPrincipal]::new($runningIdentity).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
$ruleName = "InteractiveSshd-TCP-$Port"
if ($isElevated) {
    Write-Verbose "Opening inbound TCP $Port for $sshd (rule $ruleName)."
    Remove-NetFirewallRule -Name $ruleName -ErrorAction Ignore
    New-NetFirewallRule -Name $ruleName -DisplayName "OpenSSH in the interactive session (TCP $Port)" `
        -Direction Inbound -Protocol TCP -LocalPort $Port -Program $sshd -Action Allow | Out-Null
} elseif (-not (Get-NetFirewallRule -Name $ruleName -ErrorAction Ignore)) {
    Write-Warning "Not elevated, so inbound TCP $Port is not open in the firewall. Re-run elevated once."
}

if (Get-ScheduledTask -TaskName $taskName -ErrorAction Ignore) {
    Write-Verbose "Stopping the existing $taskName task."
    Stop-ScheduledTask -TaskName $taskName
}
# Stopping the task ends conhost; make sure the sshd it hosted has released the port too.
Get-CimInstance Win32_Process -Filter "Name = 'sshd.exe'" -Verbose:$false |
    Where-Object CommandLine -like "*$configPath*" |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force }

# conhost --headless runs sshd with a console but no window on the desktop, and -D
# keeps sshd in the foreground so the task lives as long as sshd. conhost is a real
# system exe, so it launches reliably from Task Scheduler (unlike an MSIX pwsh alias).
$conhost = Join-Path $env:SystemRoot 'System32\conhost.exe'
$action = New-ScheduledTaskAction -Execute $conhost `
    -Argument "--headless `"$sshd`" -D -f `"$configPath`" -E `"$logPath`""
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $userId
# Interactive: run in the user's desktop session. RunLevel Highest (elevated) so
# the sshd can launch an MSIX execution alias (e.g. the Store pwsh), which a
# non-elevated process in the session cannot - the port-22 service gets this via
# its SYSTEM token.
$principal = New-ScheduledTaskPrincipal -UserId $userId -LogonType Interactive -RunLevel $RunLevel
# A zero limit stops Task Scheduler from killing sshd after its 72-hour default. Hidden
# keeps the task out of the default Task Scheduler view.
$settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -Hidden `
    -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew
Write-Verbose "Registering $taskName to start at $userId's logon."
Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Principal $principal `
    -Settings $settings -Description "sshd on TCP $Port in ${userId}'s interactive session" -Force -Verbose:$false | Out-Null

# sshd binds within a second or two of starting; give it up to 10 s per attempt. One attempt
# that finds nothing listening is repaired by ending that port's sshd and starting the task again.
$listener = $null
foreach ($attempt in 1, 2) {
    Write-Verbose "Starting $taskName (attempt $attempt)."
    Start-ScheduledTask -TaskName $taskName
    $deadline = (Get-Date).AddSeconds(10)
    do {
        $listener = Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction Ignore |
            Where-Object { (Get-Process -Id $_.OwningProcess -ErrorAction Ignore).Path -eq $sshd } |
            Select-Object -First 1
        if ($listener) { break }
        Start-Sleep -Milliseconds 500
    } while ((Get-Date) -lt $deadline)
    if ($listener) { break }
    Stop-ScheduledTask -TaskName $taskName -ErrorAction Ignore
    Get-CimInstance Win32_Process -Filter "Name = 'sshd.exe'" -Verbose:$false |
        Where-Object CommandLine -like "*$configPath*" |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction Ignore }
    Start-Sleep -Seconds 2
}

$sessionId = $null
if (-not $listener) {
    Write-Warning "sshd is not listening on TCP $Port. The task only runs while $userId is logged on interactively; see $logPath."
} else {
    $sessionId = (Get-Process -Id $listener.OwningProcess).SessionId
    Write-Verbose "sshd (PID $($listener.OwningProcess)) is listening on TCP $Port in session $sessionId."
}

# Hide the console window sshd gives each pwsh subsystem. One watcher serves every port in this
# desktop session, so it is registered once, from the shared InteractiveSshd folder.
$sharedDir = Join-Path $targetLocalAppData 'InteractiveSshd'
if (-not (Test-Path $sharedDir)) { New-Item -ItemType Directory -Path $sharedDir | Out-Null }
Copy-Item (Join-Path $PSScriptRoot 'Hide-SubsystemWindows.ps1'), (Join-Path $PSScriptRoot 'SubsystemWindows.cs') $sharedDir -Force
$hideTask = 'InteractiveSshd-HideWindows'
$hideAction = New-ScheduledTaskAction -Execute (Get-Process -Id $PID).Path `
    -Argument "-NoProfile -NoLogo -WindowStyle Hidden -File `"$(Join-Path $sharedDir 'Hide-SubsystemWindows.ps1')`""
$hideTrigger = New-ScheduledTaskTrigger -AtLogOn -User $userId
$hidePrincipal = New-ScheduledTaskPrincipal -UserId $userId -LogonType Interactive -RunLevel Highest
$hideSettings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -Hidden -MultipleInstances IgnoreNew
Register-ScheduledTask -TaskName $hideTask -Action $hideAction -Trigger $hideTrigger -Principal $hidePrincipal `
    -Settings $hideSettings -Description 'Hides the console window of SSH pwsh subsystems' -Force -Verbose:$false | Out-Null
Start-ScheduledTask -TaskName $hideTask

[pscustomobject]@{
    TaskName  = $taskName
    User      = $userId
    Port      = $Port
    Listening = [bool]$listener
    SessionId = $sessionId
    Config    = $configPath
    Log       = $logPath
}
