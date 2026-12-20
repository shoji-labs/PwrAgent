function Sync-ClaudeSkills {
    <#
    .SYNOPSIS
    Links skills owned by PowerShell modules and by the personal directives tree
    into ~/.claude/skills so Claude Code discovers them.

    .DESCRIPTION
    Directives injected with --append-system-prompt are resident in every request
    whether or not they are relevant. Skills are not: Claude Code keeps only each
    skill's name and description in context and loads the body on demand. Moving
    the bulk of the directives into skills is what takes the resident cost from
    tens of thousands of tokens down to a few hundred per skill.

    Claude Code discovers personal skills in ~/.claude/skills/<name>/SKILL.md.
    That directory is local, unsynced and per-machine, so the skills themselves
    live in the repos that own them - each module's own skills/ directory, and a
    skills/ directory beside the personal CLAUDE.md - and this function creates a
    junction (Windows) or symlink (Linux/macOS) per skill. The source of truth
    stays in git and syncs to every machine; only the links are local.

    That is also what makes a new machine cheap: clone the profile, start claude,
    and Invoke-Claude calls this function. Nothing to copy by hand, and because
    the links point at the working tree a 'git pull' updates every skill in place.

    Scans, in order:
      1. every module directory on $env:PSModulePath, for skills/*/SKILL.md
      2. the personal directives tree ($env:CLAUDE_USER_MD), for skills/*/SKILL.md

    Anthropic's own managed skills live in ~/.claude/skills/synced and are never
    touched. A real (non-link) directory already sitting at a target name is left
    alone and reported, so a hand-written skill is never clobbered.

    .PARAMETER HomeDir
    Platform-appropriate user home directory. Defaults to the UserProfile folder.

    .PARAMETER SkillsRoot
    The skills directory an agent reads. Defaults to Claude Code's, ~/.claude/skills;
    Invoke-Agent passes each other agent's own (~/.agents/skills, ~/.qwen/skills).

    .PARAMETER Force
    Replace an existing junction/symlink even when it points somewhere else.
    Real directories are still never removed.

    .PARAMETER Quiet
    Suppress the per-link host output; the summary object is still returned.

    .EXAMPLE
    Sync-ClaudeSkills -Verbose

    .EXAMPLE
    Sync-ClaudeSkills -WhatIf
    Show which skills would be linked without touching the filesystem.

    .LINK
    https://shoji-labs.github.io/docs/pwragent/sync-claudeskills
    #>
    [CmdletBinding(SupportsShouldProcess, HelpUri = 'https://shoji-labs.github.io/docs/pwragent/sync-claudeskills')]
    param(
        [string]$HomeDir = [System.Environment]::GetFolderPath('UserProfile'),
        [string]$SkillsRoot,
        [switch]$Force,
        [switch]$Quiet
    )

    $skillsRoot = if ($SkillsRoot) { $SkillsRoot } else { Join-Path $HomeDir '.claude' 'skills' }
    if (-not (Test-Path -LiteralPath $skillsRoot)) {
        Write-Verbose "Creating skills root: $skillsRoot"
        if ($PSCmdlet.ShouldProcess($skillsRoot, 'Create skills directory')) {
            New-Item -ItemType Directory -Path $skillsRoot -Force | Out-Null
        }
    }

    # --- Collect candidate skill source directories ---
    $candidates = [System.Collections.Generic.List[object]]::new()

    # Deduplicate on the RESOLVED skills directory, not on the root that led to
    # it. The same tree is legitimately reachable by several routes - a repo is
    # both a PSModulePath parent and the CLAUDE_USER_MD tree, and PSModulePath
    # itself can list a path twice with different casing. Without this, one tree
    # is scanned twice and every skill in it looks like a name collision.
    $seenSkillDirs = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

    function Add-SkillsFromRoot {
        param([string]$SkillsDir, [string]$Owner)
        if (-not (Test-Path -LiteralPath $SkillsDir)) { return }
        $resolvedSkillsDir = (Resolve-Path -LiteralPath $SkillsDir).Path
        if (-not $seenSkillDirs.Add($resolvedSkillsDir)) {
            Write-Verbose "Already scanned '$resolvedSkillsDir'; skipping duplicate route via $Owner."
            return
        }
        foreach ($d in (Get-ChildItem -LiteralPath $SkillsDir -Directory -ErrorAction SilentlyContinue)) {
            $manifest = Join-Path $d.FullName 'SKILL.md'
            if (-not (Test-Path -LiteralPath $manifest)) {
                Write-Verbose "Skipping '$($d.Name)' under $Owner - no SKILL.md."
                continue
            }
            $candidates.Add([pscustomobject]@{
                Name   = $d.Name
                Source = $d.FullName
                Owner  = $Owner
            })
        }
    }

    $seenModuleDirs = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $seenRepoRoots  = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

    foreach ($modulePath in ($env:PSModulePath -split [System.IO.Path]::PathSeparator)) {
        if ([string]::IsNullOrWhiteSpace($modulePath) -or -not (Test-Path -LiteralPath $modulePath)) { continue }

        # Per-module skills: <Name>/skills/<skill>/SKILL.md, or <Name>/<version>/skills/... for a Gallery install
        foreach ($modDir in (Get-ChildItem -LiteralPath $modulePath -Directory -ErrorAction SilentlyContinue)) {
            if (-not $seenModuleDirs.Add($modDir.FullName)) { continue }
            $skillsDir = Join-Path $modDir.FullName 'skills'
            if (-not (Test-Path -LiteralPath $skillsDir)) {
                # A Gallery install keeps each version in a folder of its own: use the newest.
                $newest = Get-ChildItem -LiteralPath $modDir.FullName -Directory -ErrorAction SilentlyContinue |
                    Where-Object { $_.Name -as [version] } |
                    Sort-Object { [version]$_.Name } -Descending |
                    Select-Object -First 1
                if ($newest) { $skillsDir = Join-Path $newest.FullName 'skills' }
            }
            Add-SkillsFromRoot -SkillsDir $skillsDir -Owner $modDir.Name
        }

        # Repo-level skills: the directives repo that OWNS a Modules directory
        # also gets a skills/ of its own, at <repo>/skills. Deriving the root
        # from PSModulePath rather than hardcoding it is what makes this work
        # unchanged on another machine - the personal PowerShell and PSModules
        # repos here, and a differently-located internal repo elsewhere, are all
        # found the same way with no configuration.
        $repoRoot = Split-Path -Parent $modulePath
        if ($repoRoot -and (Test-Path -LiteralPath $repoRoot) -and $seenRepoRoots.Add($repoRoot)) {
            Add-SkillsFromRoot -SkillsDir (Join-Path $repoRoot 'skills') -Owner (Split-Path -Leaf $repoRoot)
        }
    }

    # Explicit escape hatch for a skills tree that is not beside a Modules
    # directory. Path-separator delimited, same convention as PSModulePath.
    if ($env:CLAUDE_SKILL_DIRS) {
        foreach ($extra in ($env:CLAUDE_SKILL_DIRS -split [System.IO.Path]::PathSeparator)) {
            if ([string]::IsNullOrWhiteSpace($extra)) { continue }
            try { $extraResolved = Invoke-Expression "`"$extra`"" } catch {
                Write-Warning "CLAUDE_SKILL_DIRS entry failed to evaluate: $extra"
                continue
            }
            if (-not (Test-Path -LiteralPath $extraResolved)) {
                Write-Warning "CLAUDE_SKILL_DIRS entry does not exist: $extraResolved"
                continue
            }
            if ($seenRepoRoots.Add($extraResolved)) {
                Add-SkillsFromRoot -SkillsDir $extraResolved -Owner (Split-Path -Leaf $extraResolved)
            }
        }
    }

    if ($env:CLAUDE_USER_MD) {
        try {
            $resolvedUserMd = Invoke-Expression "`"$env:CLAUDE_USER_MD`""
        } catch {
            Write-Warning "CLAUDE_USER_MD expression failed to evaluate: $env:CLAUDE_USER_MD"
            $resolvedUserMd = $null
        }
        if ($resolvedUserMd -and (Test-Path -LiteralPath $resolvedUserMd)) {
            # CLAUDE_USER_MD may point at either the directives file or its directory.
            $userRoot = if (Test-Path -LiteralPath $resolvedUserMd -PathType Leaf) {
                Split-Path -Parent $resolvedUserMd
            } else { $resolvedUserMd }
            Add-SkillsFromRoot -SkillsDir (Join-Path $userRoot 'skills') -Owner 'personal'
        }
    }

    # --- Link them ---
    $onWindows = $IsWindows -or $env:OS -eq 'Windows_NT'
    $linkType = if ($onWindows) { 'Junction' } else { 'SymbolicLink' }

    $linked = 0; $already = 0; $skipped = 0
    $claimed = @{}

    foreach ($skill in ($candidates | Sort-Object Name)) {
        if ($skill.Name -eq 'synced') {
            Write-Warning "Refusing to link a skill named 'synced' from $($skill.Owner) - that name is reserved by Claude Code."
            $skipped++
            continue
        }

        if ($claimed.ContainsKey($skill.Name)) {
            Write-Warning "Skill name collision: '$($skill.Name)' provided by both $($claimed[$skill.Name]) and $($skill.Owner). Keeping the first; rename one of them."
            $skipped++
            continue
        }
        $claimed[$skill.Name] = $skill.Owner

        $target = Join-Path $skillsRoot $skill.Name
        $existing = Get-Item -LiteralPath $target -Force -ErrorAction SilentlyContinue

        if ($existing -and -not $existing.LinkType) {
            Write-Warning "'$target' is a real directory, not a link - leaving it alone. Move or delete it to let $($skill.Owner) own this skill."
            $skipped++
            continue
        }

        if ($existing -and $existing.LinkType) {
            $currentTarget = @($existing.Target)[0]
            $currentResolved = (Resolve-Path -LiteralPath $currentTarget -ErrorAction SilentlyContinue).Path
            $sourceResolved  = (Resolve-Path -LiteralPath $skill.Source -ErrorAction SilentlyContinue).Path
            $sameTarget = if ($currentResolved -and $sourceResolved) {
                $currentResolved -eq $sourceResolved
            } else { $currentTarget -eq $skill.Source }

            if ($sameTarget) {
                Write-Verbose "'$($skill.Name)' already linked to $($skill.Source)"
                $already++
                continue
            }

            # A link whose target no longer exists is simply broken - a skill
            # that moved owner, or a source tree that was deleted. Repointing it
            # loses nothing, so heal it without demanding -Force; that is what
            # makes calling this on every launch self-correcting.
            $dangling = -not $currentResolved
            if ($dangling) {
                Write-Verbose "'$($skill.Name)' pointed at a missing target '$currentTarget'; repointing."
            } elseif (-not $Force) {
                Write-Warning "'$($skill.Name)' is linked to '$currentTarget', not '$($skill.Source)'. Re-run with -Force to repoint it."
                $skipped++
                continue
            }
            if ($PSCmdlet.ShouldProcess($target, "Remove stale $linkType")) {
                Remove-Item -LiteralPath $target -Force -Recurse -ErrorAction Stop
            }
        }

        if ($PSCmdlet.ShouldProcess($target, "Create $linkType to $($skill.Source)")) {
            try {
                New-Item -ItemType $linkType -Path $target -Target $skill.Source -ErrorAction Stop | Out-Null
                $linked++
                if (-not $Quiet) {
                    Write-Host "  + $($skill.Name) -> $($skill.Owner)"
                }
            } catch {
                Write-Warning "Failed to link '$($skill.Name)': $($_.Exception.Message)"
                $skipped++
            }
        }
    }

    if (-not $Quiet -and ($linked -gt 0 -or $skipped -gt 0)) {
        Write-Host "Skills: $linked linked, $already already current, $skipped skipped" -ForegroundColor Cyan
    } else {
        Write-Verbose "Skills: $linked linked, $already already current, $skipped skipped"
    }

    [pscustomobject]@{
        Linked   = $linked
        Current  = $already
        Skipped  = $skipped
        Total    = $candidates.Count
        Root     = $skillsRoot
        LinkType = $linkType
    }
}
