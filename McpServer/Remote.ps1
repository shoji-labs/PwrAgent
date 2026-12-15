function New-RemoteSessionRunspace {
    # The session runspace on another machine, over ssh: pwsh's SSH remoting, which needs a
    # 'Subsystem powershell' line in that machine's sshd_config. ComputerName may be an alias from
    # ~/.ssh/config; with -Port 0 the port, user and key then come from that entry.
    [CmdletBinding()]
    param()

    $connection = [System.Management.Automation.Runspaces.SSHConnectionInfo]::new(
        $script:UserName, $script:ComputerName, $script:KeyFilePath, $script:Port,
        $script:Subsystem, ($script:ConnectingTimeoutSeconds * 1000))
    $remoteRunspace = [runspacefactory]::CreateRunspace($connection)
    $null = $script:StrayOut.GetStringBuilder().Clear()
    try {
        $remoteRunspace.Open()
    } catch {
        # ssh's own explanation arrives on Console.Out, not in the exception.
        $sshText = $script:StrayOut.ToString().Trim()
        $reason = $_.Exception.GetBaseException().Message
        throw $(if ($sshText) { "$reason ($sshText)" } else { $reason })
    }
    return $remoteRunspace
}

function Resolve-RemoteProfilesToSource {
    # $PROFILE does not exist inside a remoting runspace, so the chain is rebuilt there, in pwsh's order.
    if ($script:NoProfile) { return @() }
    if ($script:ProfilePath) { return @($script:ProfilePath) }

    $res = Invoke-InSession -Internal -TimeoutSeconds 30 -Code @'
$userDir = if ($IsWindows) { Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'PowerShell' }
           else { Join-Path ($env:XDG_CONFIG_HOME ?? (Join-Path $HOME '.config')) 'powershell' }
Join-Path $PSHOME 'profile.ps1'
Join-Path $PSHOME 'Microsoft.PowerShell_profile.ps1'
Join-Path $userDir 'profile.ps1'
Join-Path $userDir 'Microsoft.PowerShell_profile.ps1'
'@
    return @(([string]$res.Text -split '\r?\n') | ForEach-Object { $_.Trim() } | Where-Object { $_ })
}

function Publish-ExecFileToRemote {
    # Exec file= names a script on the machine the agent is working on, which for a remote server is the
    # local scratch pad. The text is copied to the remote temp directory, named by its hash so two
    # versions never collide, and the remote path is what runs.
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$LocalPath)

    $text = Get-Content -LiteralPath $LocalPath -Raw
    $hash = [Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData([System.Text.Encoding]::UTF8.GetBytes($text))).Substring(0, 8)
    $proxy = $script:Runspace.SessionStateProxy
    $proxy.SetVariable('__pwrShipName', "$hash-$(Split-Path -Leaf $LocalPath)")
    $proxy.SetVariable('__pwrShipText', $text)
    $res = Invoke-InSession -Internal -TimeoutSeconds 60 -Code @'
try {
    $dir = Join-Path ([IO.Path]::GetTempPath()) 'pwragent-ship'
    $null = New-Item -ItemType Directory -Force -Path $dir
    $path = Join-Path $dir $__pwrShipName
    [IO.File]::WriteAllText($path, $__pwrShipText, [Text.UTF8Encoding]::new($true))
    $path
} finally { Remove-Variable __pwrShip* -Scope Global -ErrorAction SilentlyContinue }
'@
    if ($res.HadError) { throw "Could not copy '$LocalPath' to $($script:ComputerName): $($res.Text)" }
    return (([string]$res.Text -split '\r?\n') | ForEach-Object { $_.Trim() } | Where-Object { $_ } | Select-Object -Last 1)
}

function Test-RemoteFile {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    $res = Invoke-InSession -Internal -TimeoutSeconds 30 -Code "Test-Path -LiteralPath '$($Path.Replace("'", "''"))' -PathType Leaf"
    return ([string]$res.Text).Trim() -eq 'True'
}
