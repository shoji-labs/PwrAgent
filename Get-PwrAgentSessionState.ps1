function Get-PwrAgentSessionState {
    <#
    .SYNOPSIS
        Classify the session state this session created - variables AND
        functions - and serialize what can safely be written to disk.

    .DESCRIPTION
        Both kinds of state are provider-backed objects, which is what makes a
        single mechanism work for both:

        - A variable is a System.Management.Automation.PSVariable in the
          Variable: drive, carrying Name, Value, Description, Options,
          Visibility and Attributes. Storing only name and value - as this did
          before - silently drops the rest.
        - A function is a System.Management.Automation.FunctionInfo in the
          Function: drive, whose Definition is the body as text. Text is a
          better thing to persist than any object graph: tiny, lossless and
          restorable with Set-Item Function:\global:<name>.

        Scope matters, and here it collapses to one case. The MCP server runs
        every call through AddScript(), which executes in the runspace's GLOBAL
        scope - measured, not assumed - so a bare '$x = 1' or 'function f {}' in
        a tool call lands in the global drive exactly as an explicitly scoped
        one would. Global is therefore the only scope with session state in it,
        and the only one read here; anything the agent deliberately put in
        script or private scope is left alone.

        Membership is a diff against the baselines recorded once the profile
        chain finished loading, so the profile's own variables and functions
        stay out.

        Nothing is written blindly. Secrets by name, live handles by type, and
        oversized values are skipped; a function that shadows one a loaded
        module provides is skipped too, because restoring a stale copy of
        module code into a later session is a trap rather than a recovery.
        Every decision is reported - a silent drop is the one outcome worth
        avoiding.

    .OUTPUTS
        One pscustomobject per candidate: Kind (Variable/Function), Name,
        TypeName, Status, Reason, SizeKB, Xml, Definition, Description, Options,
        Visibility.
    #>
    [CmdletBinding()]
    param(
        [int]$Depth = 4,
        [int]$MaxVariableKB = 256,
        [int]$MaxItemCount = 50000
    )

    $secretish = '(?i)password|passwd|secret|token|apikey|api_key|credential|privatekey|\bcred\b|\bpat\b'

    # ---- variables -------------------------------------------------------

    $varBaseline = $global:PwrAgentVariableBaseline
    if (-not $varBaseline) {
        Write-Verbose 'No $global:PwrAgentVariableBaseline - this server predates it, or the profile never loaded. Falling back to a name denylist, which is cruder.'
        $varBaseline = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    }

    # Bookkeeping of our own. PwrAgentContext travels in the file's own Context
    # section, so capturing it here would double the payload.
    $ownNames = @(
        'PwrAgentContext'
        'PwrAgentVariableBaseline'
        'PwrAgentFunctionBaseline'
        'PwrAgentRestored'
        'PwrAgentRestoredFrom'
        'PwrAgentMcpSession'
    )

    # Matched against the type and every base type, so a derived stream or a
    # specific job type is caught by its parent's name.
    $liveTypePrefixes = @(
        'System.Diagnostics.Process'
        'System.Management.Automation.Runspaces.Runspace'
        'System.Management.Automation.Runspaces.PSSession'
        'System.Management.Automation.Job'
        'System.Management.Automation.PowerShell'
        'System.Management.Automation.PSCredential'
        'System.Security.SecureString'
        'System.Threading'
        'System.Threading.Tasks.Task'
        'System.IO.Stream'
        'System.IO.TextReader'
        'System.IO.TextWriter'
        'System.Net.Sockets'
        'System.Net.Http'
        'System.Runtime.InteropServices.SafeHandle'
        'System.Collections.Concurrent'
        'System.Data.Common.DbConnection'
    )

    # Variables live in the Variable: PSDrive, so 'Get-ChildItem Variable:' is
    # the idiomatic enumeration - but it reports the CURRENT scope chain, and
    # this function runs inside a module, whose chain is module->global.
    # Get-Variable -Scope Global addresses the same provider store with the
    # scope named explicitly, which is the only way to be sure the names and
    # values are the ones a tool call would see.
    foreach ($v in (Get-Variable -Scope Global -ErrorAction SilentlyContinue)) {
        if ($varBaseline.Count -gt 0 -and $varBaseline.Contains($v.Name)) { continue }
        if ($ownNames -contains $v.Name) { continue }
        if ($v.Name -like '__pwrAgent*') { continue }
        # The background-job table holds live Job objects inside a Dictionary, which
        # the type check above does not see. Serialized, the jobs come back as dead
        # copies (Job is no longer a Job), and Wait/Jobs then fail with "Cannot bind
        # argument to parameter 'Job' because it is null".
        if ($v.Name -eq 'PwrAgentJobs') { continue }
        # A constant cannot be re-created on restore, so saving it is a lie.
        if ($v.Options -band [System.Management.Automation.ScopedItemOptions]::Constant) { continue }
        if ($varBaseline.Count -eq 0 -and $v.Name -match '^(PS|PID|HOME|PROFILE|Host|Error|args|input|_|true|false|null)') { continue }

        $value    = $v.Value
        $typeName = if ($null -eq $value) { '$null' } else { $value.GetType().FullName }

        # The PSVariable's own metadata, which name-and-value storage dropped.
        $record = [ordered]@{
            Kind        = 'Variable'
            Name        = $v.Name
            TypeName    = $typeName
            Status      = 'Skipped'
            Reason      = $null
            SizeKB      = 0
            Xml         = $null
            Definition  = $null
            Description = $v.Description
            Options     = [string]$v.Options
            Visibility  = [string]$v.Visibility
        }

        if ($v.Name -match $secretish) {
            $record.Reason = 'name suggests a secret'
            [pscustomobject]$record
            continue
        }

        if ($null -ne $value) {
            $chain = @()
            for ($t = $value.GetType(); $null -ne $t; $t = $t.BaseType) { $chain += $t.FullName }
            $hit = $liveTypePrefixes | Where-Object { $p = $_; $chain | Where-Object { $_ -and $_.StartsWith($p) } } | Select-Object -First 1
            if ($hit) {
                $record.Reason = "live handle ($hit) - cannot be restored"
                [pscustomobject]$record
                continue
            }

            # Count first, serialize second: the whole point of a cap is not to
            # materialize the thing that would blow past it.
            if ($value -is [System.Collections.ICollection] -and $value.Count -gt $MaxItemCount) {
                $record.Reason = "collection of $($value.Count) items exceeds MaxItemCount $MaxItemCount"
                [pscustomobject]$record
                continue
            }
        }

        try {
            $xml  = [System.Management.Automation.PSSerializer]::Serialize($value, $Depth)
            $size = [math]::Round([System.Text.Encoding]::UTF8.GetByteCount($xml) / 1KB, 1)
            if ($size -gt $MaxVariableKB) {
                $record.Reason = "serialized to $size KB, over MaxVariableKB $MaxVariableKB"
                $record.SizeKB = $size
                [pscustomobject]$record
                continue
            }
            $record.Status = 'Saved'
            $record.SizeKB = $size
            $record.Xml    = $xml
        } catch {
            # Per-variable isolation is the point: one object that refuses to
            # serialize must not take the whole save with it.
            $record.Reason = "serialization failed: $($_.Exception.Message)"
        }

        [pscustomobject]$record
    }

    # ---- functions -------------------------------------------------------

    $fnBaseline = $global:PwrAgentFunctionBaseline
    if (-not $fnBaseline) {
        Write-Verbose 'No $global:PwrAgentFunctionBaseline; skipping functions rather than guessing which belong to the profile.'
        return
    }

    foreach ($f in (Get-ChildItem -LiteralPath 'Function:' -ErrorAction SilentlyContinue)) {
        if ($fnBaseline.Contains($f.Name)) { continue }
        if ($f.Name -like '*PwrAgent*') { continue }

        $record = [ordered]@{
            Kind        = 'Function'
            Name        = $f.Name
            TypeName    = 'System.Management.Automation.FunctionInfo'
            Status      = 'Skipped'
            Reason      = $null
            SizeKB      = 0
            Xml         = $null
            Definition  = $null
            Description = $null
            Options     = [string]$f.Options
            Visibility  = [string]$f.Visibility
        }

        if ($f.Options -band [System.Management.Automation.ScopedItemOptions]::Constant) {
            $record.Reason = 'constant - cannot be re-created on restore'
            [pscustomobject]$record
            continue
        }

        # A module function reached the Function: drive by being exported, not
        # by being written here. It also appears with no Module when something
        # dot-sourced a copy over it, which is the dangerous case: restoring
        # that copy into a later session resurrects stale module code under a
        # name the module owns.
        if ($f.Module) {
            $record.Reason = "provided by module $($f.Module)"
            [pscustomobject]$record
            continue
        }
        $shadowed = @(Get-Command -Name $f.Name -All -ErrorAction SilentlyContinue | Where-Object { $_.Module })
        if ($shadowed.Count -gt 0) {
            $record.Reason = "shadows $($shadowed[0].Module) - restoring a stale copy would mask the module"
            [pscustomobject]$record
            continue
        }

        $def = [string]$f.Definition
        $size = [math]::Round([System.Text.Encoding]::UTF8.GetByteCount($def) / 1KB, 1)
        if ($size -gt $MaxVariableKB) {
            $record.Reason = "definition is $size KB, over MaxVariableKB $MaxVariableKB"
            $record.SizeKB = $size
            [pscustomobject]$record
            continue
        }

        # Stored verbatim. A function body could carry a literal credential, and
        # that is a known, deliberate gap for now: getting the state captured
        # correctly comes first, and the redaction that covers the command log
        # and variable values is not extended here yet.
        $record.Status     = 'Saved'
        $record.SizeKB     = $size
        $record.Definition = $def
        [pscustomobject]$record
    }
}
