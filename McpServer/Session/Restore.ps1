$__pwrAgentId = $env:CLAUDE_CODE_SESSION_ID
if ($__pwrAgentId -and (Get-Command Import-Context -ErrorAction SilentlyContinue)) {
    # The path Save-Context writes to, built with Join-Path so it holds on macOS and Linux.
    $__pwrAgentFile = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'PwrAgent' 'sessions' $__pwrAgentId 'context.clixml'
    if (Test-Path -LiteralPath $__pwrAgentFile) {
        $__pwrAgentAge = [math]::Round(((Get-Date) - (Get-Item -LiteralPath $__pwrAgentFile).LastWriteTime).TotalMinutes)
        $__pwrAgentRestore = Import-Context -Path $__pwrAgentFile -Mode Replace -RestoreInPlace
        "$($__pwrAgentRestore.Imported) entries and $($__pwrAgentRestore.VariablesRestored) variables recovered from this session's own save, $__pwrAgentAge min old"
    }
}
