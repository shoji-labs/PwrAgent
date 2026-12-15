#Requires -Version 7.3
<#
.SYNOPSIS
    Enable pwsh SSH remoting (the 'powershell' sshd subsystem) on the OpenSSH service of Windows machines.
.DESCRIPTION
    The Pwsh MCP server's -ComputerName mode, and New-PSSession -HostName, start the
    'powershell' subsystem on the target. This adds `Subsystem powershell <pwsh> -sshs
    -NoLogo -NoProfile` to the port 22 service's sshd_config, beside the sftp line (a line
    after a Match block would belong to that block), validates the result with sshd -t,
    restores the backup if it is rejected, and restarts the service.

    Idempotent: a config that already holds the right line is left alone, and a pwsh path
    that changed (a Store update moves the versioned folder) is rewritten.

    The restart ends the ssh session this runs in, so it is done by a one-shot SYSTEM task
    a few seconds after the script returns. It must run elevated; an ssh session of an
    administrator already is. The session sshd on port 23 is Install-InteractiveSshd.ps1.

    Run it from your local machine. With -ComputerName it copies itself to each remote over
    ssh and runs there; without it, it changes this machine.
.PARAMETER ComputerName
    One or more machines to change over ssh (an ssh alias or a host name). Omit to change
    this machine.
.PARAMETER ConfigPath
    The service's sshd_config.
.EXAMPLE
    ./Set-SshdPowerShellSubsystem.ps1 -ComputerName host1, host2
#>
[CmdletBinding()]
param(
    [string[]]$ComputerName,
    [string]$ConfigPath = 'C:\ProgramData\ssh\sshd_config'
)

$ErrorActionPreference = 'Stop'

if ($ComputerName) {
    foreach ($machine in $ComputerName) {
        # Relative to the remote home directory, where scp and ssh both start.
        $remoteDir = 'AppData/Local/Temp'
        $remoteScript = "$remoteDir/$(Split-Path -Leaf $PSCommandPath)"
        Write-Verbose "Copying script to ${machine}:$remoteDir."
        scp -q $PSCommandPath "${machine}:$remoteDir/"
        if ($LASTEXITCODE -ne 0) {
            Write-Error "scp to $machine failed (exit $LASTEXITCODE)."
            continue
        }
        Write-Verbose "Running on ${machine}."
        ssh $machine "pwsh -NoProfile -File $remoteScript"
        if ($LASTEXITCODE -ne 0) {
            Write-Error "Change on $machine failed (exit $LASTEXITCODE)."
        }
    }
    return
}

$pwshPath = (Get-Process -Id $PID).Path
# The 8.3 short path avoids the space in "Program Files", which sshd_config does not take unquoted.
$short = (New-Object -ComObject Scripting.FileSystemObject).GetFile($pwshPath).ShortPath.Replace('\', '/')
$wanted = "Subsystem powershell $short -sshs -NoLogo -NoProfile"

$current = @(Get-Content -LiteralPath $ConfigPath)
$existing = @($current | Where-Object { $_ -match '^\s*Subsystem\s+powershell\s' })
if ($existing.Count -eq 1 -and $existing[0].Trim() -eq $wanted) {
    "already configured: $wanted"
    return
}

$backup = "$ConfigPath.bak-$(Get-Date -Format yyyyMMddHHmmss)"
Copy-Item -LiteralPath $ConfigPath -Destination $backup
$kept = [System.Collections.Generic.List[string]]::new([string[]]@($current | Where-Object { $_ -notmatch '^\s*Subsystem\s+powershell\s' }))
$sftpAt = $kept.FindIndex({ param($l) $l -match '^\s*Subsystem\s+sftp\s' })
if ($sftpAt -ge 0) { $kept.Insert($sftpAt + 1, $wanted) } else { $kept.Insert(0, $wanted) }
Set-Content -LiteralPath $ConfigPath -Value $kept

$sshd = Join-Path $env:SystemRoot 'System32\OpenSSH\sshd.exe'
& $sshd -t -f $ConfigPath
if ($LASTEXITCODE -ne 0) {
    Copy-Item -LiteralPath $backup -Destination $ConfigPath -Force
    throw "sshd -t rejected the new config; restored $backup."
}
"wrote: $wanted (backup $backup)"

# Windows PowerShell, not pwsh: one machine's restart task failed with pwsh and worked with this.
$action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument '-NoProfile -Command "Start-Sleep 4; Restart-Service sshd -Force"'
$null = Register-ScheduledTask -TaskName 'RestartSshdForSubsystem' -Action $action -User 'SYSTEM' -RunLevel Highest -Force
Start-ScheduledTask -TaskName 'RestartSshdForSubsystem'
'sshd restart scheduled'
