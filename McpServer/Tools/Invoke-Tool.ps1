function Invoke-Tool {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Name, $Arguments, $ProgressToken)

    switch ($Name) {
        'Exec' {
            $code = [string]$Arguments.code
            $execFile = [string]$Arguments.file
            if ($execFile) {
                $isLocalFile = Test-Path -LiteralPath $execFile -PathType Leaf
                if (-not $isLocalFile -and -not $script:ComputerName) {
                    return [pscustomobject]@{ Text = "ERROR: file '$execFile' was not found."; HadError = $true }
                }
                if ($isLocalFile) {
                    $parseTokens = $null
                    $parseErrors = $null
                    $null = [System.Management.Automation.Language.Parser]::ParseFile($execFile, [ref]$parseTokens, [ref]$parseErrors)
                    if ($parseErrors) {
                        $parseLines = @($parseErrors | Select-Object -First 5 | ForEach-Object { "  line $($_.Extent.StartLineNumber): $($_.Message)" }) -join "`n"
                        return [pscustomobject]@{ Text = "ParserError in ${execFile}; nothing was run:`n$parseLines"; HadError = $true }
                    }
                    # A local script is copied over and the copy runs; a path that exists only remotely runs as is.
                    if ($script:ComputerName) {
                        try { $execFile = Publish-ExecFileToRemote -LocalPath $execFile } catch {
                            return [pscustomobject]@{ Text = "ERROR: $($_.Exception.Message)"; HadError = $true }
                        }
                    }
                } elseif (-not (Test-RemoteFile -Path $execFile)) {
                    return [pscustomobject]@{ Text = "ERROR: file '$execFile' was not found, locally or on $script:ComputerName."; HadError = $true }
                }
            }
            if ($Arguments.background) {
                if ([string]::IsNullOrWhiteSpace($code) -and -not $execFile) {
                    return [pscustomobject]@{ Text = "ERROR: 'code' or 'file' is required."; HadError = $true }
                }
                $script:JobsStarted++
                $jobName = [string]$Arguments.name
                if ([string]::IsNullOrWhiteSpace($jobName)) { $jobName = "Job$($script:JobsStarted)" }
                $proxy = $script:Runspace.SessionStateProxy
                $proxy.SetVariable('__pwrJobName', $jobName)
                $proxy.SetVariable('__pwrJobCode', $code)
                $proxy.SetVariable('__pwrJobFile', $execFile)
                $proxy.SetVariable('__pwrJobArgs', $Arguments.arguments)
                Write-Diag "Exec background job '$jobName'"
                return Invoke-InSession -Internal -TimeoutSeconds 30 -Code 'try { Start-PwrAgentJob -Name $__pwrJobName -Code $__pwrJobCode -File $__pwrJobFile -Arguments $__pwrJobArgs } finally { Remove-Variable __pwrJob* -Scope Global -ErrorAction SilentlyContinue }'
            }
            if ($execFile) {
                $proxy = $script:Runspace.SessionStateProxy
                $proxy.SetVariable('__pwrExecFile', $execFile)
                $proxy.SetVariable('__pwrExecArgs', $Arguments.arguments)
                $code = 'try { & $__pwrExecFile @__pwrExecArgs } finally { Remove-Variable __pwrExec* -Scope Global -ErrorAction SilentlyContinue }'
            }
            if ([string]::IsNullOrWhiteSpace($code)) {
                return [pscustomobject]@{ Text = "ERROR: 'code' is required."; HadError = $true }
            }
            $timeout = 10
            if ($null -ne $Arguments.timeoutSeconds) {
                $timeout = [math]::Min([math]::Max([int]$Arguments.timeoutSeconds, 1), 600)
            }
            $script:CallCount++
            Write-Diag "Exec #$script:CallCount (timeout ${timeout}s)"
            return Invoke-InSession -Code $code -TimeoutSeconds $timeout -ProgressToken $ProgressToken
        }

        'Wait' {
            $jobName = [string]$Arguments.name
            if ([string]::IsNullOrWhiteSpace($jobName)) {
                return [pscustomobject]@{ Text = "ERROR: 'name' is required."; HadError = $true }
            }
            $waitSeconds = 30
            if ($null -ne $Arguments.timeoutSeconds) {
                $waitSeconds = [math]::Min([math]::Max([int]$Arguments.timeoutSeconds, 1), 300)
            }
            $script:Runspace.SessionStateProxy.SetVariable('__pwrWaitName', $jobName)
            return Invoke-InSession -Internal -TimeoutSeconds ($waitSeconds + 30) -Code "try { Wait-PwrAgentJob -Name `$__pwrWaitName -TimeoutSeconds $waitSeconds } finally { Remove-Variable __pwrWaitName -Scope Global -ErrorAction SilentlyContinue }"
        }

        'Jobs' {
            return Invoke-InSession -Internal -TimeoutSeconds 30 -Code 'Get-PwrAgentJobs | Format-Table -AutoSize'
        }

        'State' {
            # The probe runs in the session's global scope, exactly as a
            # tool call does, so a bare $vars here was not scratch - it
            # became session state: 130 live PSVariable objects, 2.2 MB
            # serialized, which every later save then classified and
            # threw away. '& { }' is a child scope and leaks nothing.
            $probe = @'
& {
    $vars = Get-Variable -Scope Global -ErrorAction SilentlyContinue |
Where-Object { $_.Name -notmatch '^(\?|\^|_|args|true|false|null|PSItem|PSBoundParameters)$' }
    [pscustomobject]@{
ProcessId             = $PID
CurrentDirectory      = (Get-Location).Path
PSVersion             = $PSVersionTable.PSVersion.ToString()
LoadedModules         = (Get-Module).Count
ModuleNames           = ((Get-Module).Name | Sort-Object) -join ', '
GlobalVariables       = $vars.Count
# Surfaced because a long-lived session can be poisoned by an imported
# module: anything in a manifest's ScriptsToProcess runs in THIS global
# scope, so a stray '$ErrorActionPreference = "Stop"' sticks for every
# later call. PwrSearch does exactly that via build.ps1.
ErrorActionPreference = $ErrorActionPreference
    }
} | Format-List
'@
            $res = Invoke-InSession -Internal -Code $probe -TimeoutSeconds 60
            $uptime = [datetime]::UtcNow - $script:StartedUtc
            $extra = "ServerUptime     : {0:hh\:mm\:ss}`nToolCallsServed  : {1}" -f $uptime, $script:CallCount
            if ($script:ComputerName) { $extra = "RemoteHost        : $script:ComputerName`n$extra" }
            return [pscustomobject]@{ Text = ($res.Text.TrimEnd() + "`n" + $extra); HadError = $res.HadError }
        }

        'Listen' {
            # The wait is over (Wait-TerminalMessage); the messages themselves are added to this
            # result like to any other (Dispatch.ps1).
            if ($script:TerminalInbox.IsEmpty) {
                return [pscustomobject]@{ Text = 'No message from the terminal. Call Listen again to keep waiting, unless the user asked you here for something else.'; HadError = $false }
            }
            return [pscustomobject]@{ Text = 'From the attached terminal. Do what each message asks, then answer it once with Reply (its number, the result); while the work is still going, report with Reply and progress=true instead. Then call Listen again.'; HadError = $false }
        }

        'Reply' {
            # The same Send-TerminalMessage the agent can call through Exec; a tool of its own because
            # an agent answers with a tool named for it far more reliably than with a command it has
            # to remember.
            $script:Runspace.SessionStateProxy.SetVariable('__pwrReplyText', [string]$Arguments.text)
            $progressSwitch = if ($Arguments.progress) { ' -Progress' } else { '' }
            return Invoke-InSession -Internal -TimeoutSeconds 30 -Code "try { Send-TerminalMessage -ReplyTo $([int]$Arguments.number) -Message `$__pwrReplyText$progressSwitch } finally { Remove-Variable __pwrReplyText -Scope Global -ErrorAction SilentlyContinue }"
        }

        'Reset' {
            Write-Diag -Level WARN 'Resetting the persistent session on request.'
            if ($script:Runspace) {
                try { $script:Runspace.Close(); $script:Runspace.Dispose() } catch {
                    Write-Diag -Level WARN "Error disposing old runspace: $($_.Exception.Message)"
                }
                $script:Runspace = $null
            }
            Initialize-SessionRunspace
            $script:CallCount = 0
            return [pscustomobject]@{ Text = 'Session reset. A clean runspace is active.'; HadError = $false }
        }

        default {
            return [pscustomobject]@{ Text = "ERROR: unknown tool '$Name'."; HadError = $true }
        }
    }
}
