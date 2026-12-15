# Background jobs for the session (Exec background=true, and the Wait and Jobs tools).
#
# A job runs in its OWN runspace (Start-ThreadJob): it does not see the session's variables or loaded
# modules, so give it a script file and pass what it needs as arguments. When it has finished, its
# output is copied into $global:<Name>Results and announced once, either by Wait or in the footer of a
# later call.
$global:PwrAgentJobs = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::OrdinalIgnoreCase)

function global:Get-PwrAgentJobVariableName {
    param([Parameter(Mandatory)][string]$Name)
    ($Name -replace '[^A-Za-z0-9_]', '_') + 'Results'
}

function global:Start-PwrAgentJob {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Name,
        [string]$Code,
        [string]$File,
        $Arguments
    )

    if (-not (Get-Command Start-ThreadJob -ErrorAction SilentlyContinue)) {
        throw 'Start-ThreadJob is not available (module Microsoft.PowerShell.ThreadJob).'
    }
    if (-not $Code -and -not $File) { throw 'a job needs code or a file' }
    $existing = $global:PwrAgentJobs[$Name]
    if ($existing -and $existing.Job.State -in 'Running', 'NotStarted') { throw "job '$Name' is still running" }
    if ($existing) {
        Remove-Job -Job $existing.Job -Force -ErrorAction SilentlyContinue
        $null = $global:PwrAgentJobs.Remove($Name)
    }

    # Start where the session is, not in the job runspace's default directory.
    $cwd = (Get-Location).Path.Replace("'", "''")
    $init = [scriptblock]::Create("Set-Location -LiteralPath '$cwd'")
    if ($File) {
        $job = Start-ThreadJob -Name $Name -InitializationScript $init -ArgumentList $File, $Arguments -ScriptBlock {
            param($scriptPath, $scriptArguments)
            & $scriptPath @scriptArguments
        }
    }
    else {
        $job = Start-ThreadJob -Name $Name -InitializationScript $init -ScriptBlock ([scriptblock]::Create($Code))
    }
    $global:PwrAgentJobs[$Name] = [pscustomobject]@{
        Name      = $Name
        Job       = $job
        StartedAt = [datetime]::UtcNow
        Harvested = $false
        Variable  = ''
        Count     = 0
        Errors    = 0
    }
    "job '$Name' started -> `$$(Get-PwrAgentJobVariableName $Name)"
}

function global:Update-PwrAgentJobs {
    # Copies the output of every finished job that has not been harvested yet into $global:<Name>Results
    # and says so, one line per job.
    [CmdletBinding()]
    param()

    foreach ($entry in @($global:PwrAgentJobs.Values)) {
        if ($entry.Harvested -or $entry.Job.State -in 'Running', 'NotStarted') { continue }
        $output = @(Receive-Job -Job $entry.Job -Keep -ErrorAction SilentlyContinue)
        $variable = Get-PwrAgentJobVariableName $entry.Name
        Set-Variable -Scope Global -Name $variable -Value $output
        $jobErrors = @($entry.Job.ChildJobs | ForEach-Object { $_.Error } | Where-Object { $_ })
        $entry.Harvested = $true
        $entry.Variable = $variable
        $entry.Count = $output.Count
        $entry.Errors = $jobErrors.Count

        $line = "job '$($entry.Name)' $($entry.Job.State): $($output.Count) result(s) in `$global:$variable"
        if ($jobErrors.Count) {
            $first = ([string]$jobErrors[0]) -replace '\s+', ' '
            if ($first.Length -gt 200) { $first = $first.Substring(0, 200) + ' ...' }
            $line += "; $($jobErrors.Count) error(s), first: $first"
        }
        $line
    }
}

function global:Get-PwrAgentJobs {
    [CmdletBinding()]
    param()

    $null = Update-PwrAgentJobs
    foreach ($entry in @($global:PwrAgentJobs.Values)) {
        $end = if ($entry.Job.PSEndTime) { $entry.Job.PSEndTime.ToUniversalTime() } else { [datetime]::UtcNow }
        [pscustomobject]@{
            Name     = $entry.Name
            State    = [string]$entry.Job.State
            Elapsed  = ($end - $entry.StartedAt).ToString('hh\:mm\:ss')
            Results  = $entry.Count
            Errors   = $entry.Errors
            Variable = $(if ($entry.Variable) { '$' + $entry.Variable } else { '' })
        }
    }
}

function global:Wait-PwrAgentJob {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Name, [int]$TimeoutSeconds = 30)

    $entry = $global:PwrAgentJobs[$Name]
    if (-not $entry) { throw "no job named '$Name'" }
    $null = Wait-Job -Job $entry.Job -Timeout $TimeoutSeconds
    $notice = @(Update-PwrAgentJobs)
    if ($notice) { $notice }
    elseif ($entry.Harvested) { "job '$Name' $($entry.Job.State); already harvested into `$global:$($entry.Variable)" }
    else { "job '$Name' is still $($entry.Job.State) after ${TimeoutSeconds}s" }
}
