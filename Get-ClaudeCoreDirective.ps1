<#
    The always-on directive files, in injection order: PwrAgent's own
    CLAUDE-core.md, then a CLAUDE-core.md at the root of each PSModulePath
    *parent* repo. That is the discovery rule skills and profiles use, so a
    directives tree other than PwrAgent's (a work tree beside a personal one)
    gets an always-on slot with nothing hardcoded.

    Only this one file name at a repo root is read. A CLAUDE.md is never
    returned, at any level: see the system prompt comment in Invoke-Claude.ps1.
#>
function Get-ClaudeCoreDirective {
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $coreFileName = 'CLAUDE-core.md'

    $directiveRoots = [System.Collections.Generic.List[string]]::new()
    $directiveRoots.Add($PSScriptRoot)
    foreach ($modulePath in ($env:PSModulePath -split [System.IO.Path]::PathSeparator)) {
        if ([string]::IsNullOrWhiteSpace($modulePath)) { continue }
        $repoRoot = Split-Path -Parent $modulePath
        if ($repoRoot) { $directiveRoots.Add($repoRoot) }
    }

    # PSModulePath can list one path twice, with different casing.
    $seenCoreFiles = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($directiveRoot in $directiveRoots) {
        $coreFile = Join-Path $directiveRoot $coreFileName
        if (-not (Test-Path -LiteralPath $coreFile -PathType Leaf)) { continue }
        $resolvedCoreFile = (Resolve-Path -LiteralPath $coreFile).Path
        if ($seenCoreFiles.Add($resolvedCoreFile)) { $resolvedCoreFile }
    }
}
