# Hides the window of every SSH pwsh subsystem (pwsh.exe -sshs) in this desktop session.
# Windows hands the subsystem's console to Windows Terminal, so Terminal windows whose title is
# the Store pwsh.exe path are hidden too. Other windows are left alone.
Add-Type -Path (Join-Path $PSScriptRoot 'SubsystemWindows.cs')
$storePwsh = Get-AppxPackage Microsoft.PowerShell | Sort-Object Version -Descending | Select-Object -First 1 |
    ForEach-Object { Join-Path $_.InstallLocation 'pwsh.exe' }
[SubsystemWindows]::TitleMarker = $storePwsh
while ($true) {
    [SubsystemWindows]::Targets.Clear()
    Get-CimInstance Win32_Process -Filter "Name='pwsh.exe'" | Where-Object { $_.CommandLine -match '-sshs' } |
        ForEach-Object { [void][SubsystemWindows]::Targets.Add([uint32]$_.ProcessId) }
    [SubsystemWindows]::TerminalPids.Clear()
    Get-Process WindowsTerminal -ErrorAction SilentlyContinue | ForEach-Object { [void][SubsystemWindows]::TerminalPids.Add([uint32]$_.Id) }
    [SubsystemWindows]::Run()
    Start-Sleep -Milliseconds 500
}
