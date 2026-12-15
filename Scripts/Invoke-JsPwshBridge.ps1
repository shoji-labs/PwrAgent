<#
.SYNOPSIS
    Answers one request from the JavaScript REPL against live objects in this pwsh session.
.DESCRIPTION
    The pwsh half of JsPwshBridge; Scripts\JsPwshBridge.js is the JavaScript half and the only
    intended caller. Objects never leave the session: anything that is not a string, bool or
    number stays in $global:JsPwshBridgeRefs and the caller gets its id back. A request names a
    root (a kept id or an expression) and a chain of member steps, and says what to return.

    $global:js stands for the JavaScript global object. Whatever session code assigns to it
    ($js.name = value) is reported in the next response and the caller assigns it to
    globalThis.name. Values the caller assigns arrive in $js the same way. A background job gets
    the same table from [AppDomain]::CurrentDomain.GetData('JsPwshBridge.js').
.PARAMETER Request
    The request as JSON: release, assign, root, steps, action, depth.
.OUTPUTS
    One line of JSON: a value, a reference, a list of either, or an error, plus pending $js writes.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string] $Request
)

if ($null -eq $global:JsPwshBridgeRefs) {
    $global:JsPwshBridgeRefs = @{}
    $global:JsPwshBridgeNextId = 0
    $global:JsPwshBridgeSent = @{}
}
if ($null -eq $global:js) {
    # Synchronized, and published process-wide, because a background job runs in another runspace
    # of this process: it cannot see $global:js, but it can fetch the same table from the AppDomain.
    $global:js = [hashtable]::Synchronized(@{})
    [AppDomain]::CurrentDomain.SetData('JsPwshBridge.js', $global:js)
}

function ConvertTo-JsPwshBridgeValue {
    param($Value)

    if ($null -eq $Value) { return @{ t = 'null' } }
    $bare = $Value.PSObject.BaseObject
    if ($bare -is [string] -or $bare -is [bool]) { return @{ t = 'val'; v = $bare } }
    if ($bare -is [char]) { return @{ t = 'val'; v = [string] $bare } }
    if ($bare -is [decimal] -or ($bare.GetType().IsPrimitive -and $bare -isnot [IntPtr] -and $bare -isnot [UIntPtr])) {
        return @{ t = 'val'; v = $bare }
    }

    $global:JsPwshBridgeNextId = $global:JsPwshBridgeNextId + 1
    $refId = $global:JsPwshBridgeNextId
    $global:JsPwshBridgeRefs["$refId"] = $Value
    $text = try { $bare.ToString() } catch { '' }
    # 120 characters: enough to recognise the object in a REPL result without costing context.
    if ($text.Length -gt 120) { $text = $text.Substring(0, 120) }
    $info = @{ t = 'ref'; id = $refId; type = $bare.GetType().FullName; text = $text }
    if ($bare -is [System.Collections.ICollection]) { $info.count = $bare.Count }
    return $info
}

function Test-JsPwshBridgeSameValue {
    param($Left, $Right)

    if ($null -eq $Left -or $null -eq $Right) { return ($null -eq $Left -and $null -eq $Right) }
    # Every PSCustomObject shares one base object, so only the wrapper tells two of them apart.
    if ($Left -is [System.Management.Automation.PSCustomObject]) { return [object]::ReferenceEquals($Left, $Right) }
    $bareLeft = $Left.PSObject.BaseObject
    $bareRight = $Right.PSObject.BaseObject
    if ([object]::ReferenceEquals($bareLeft, $bareRight)) { return $true }
    return (($bareLeft -is [string] -or $bareLeft -is [ValueType]) -and $bareLeft.Equals($bareRight))
}

$response = try {
    $requestData = $Request | ConvertFrom-Json
    foreach ($releaseId in $requestData.release) { $global:JsPwshBridgeRefs.Remove("$releaseId") }

    foreach ($assignment in $requestData.assign) {
        $assignedValue = $null
        if ($null -ne $assignment.value.ref) { $assignedValue = $global:JsPwshBridgeRefs["$($assignment.value.ref)"] }
        else { $assignedValue = $assignment.value.v }
        $global:js[$assignment.name] = $assignedValue
        $global:JsPwshBridgeSent[$assignment.name] = $assignedValue
    }

    $current = $null
    $root = $requestData.root
    if ($null -ne $root.ref) {
        $rootKey = "$($root.ref)"
        if (-not $global:JsPwshBridgeRefs.ContainsKey($rootKey)) { throw "pwsh reference $rootKey was released" }
        $current = $global:JsPwshBridgeRefs[$rootKey]
    }
    elseif ($root.expr) {
        $outputItems = @(& ([scriptblock]::Create($root.expr)))
        if ($root.array -or $outputItems.Count -gt 1) { $current = $outputItems }
        elseif ($outputItems.Count -eq 1) { $current = $outputItems[0] }
    }

    foreach ($step in $requestData.steps) {
        $stepArgs = [System.Collections.Generic.List[object]]::new()
        foreach ($argument in $step.args) {
            if ($null -ne $argument.ref) { $stepArgs.Add($global:JsPwshBridgeRefs["$($argument.ref)"]) }
            else { $stepArgs.Add($argument.v) }
        }
        $memberName = $step.name
        if ($null -eq $current) { throw "cannot $($step.op) '$memberName' on null" }
        $isStatic = $current -is [type] -and $step.op -ne 'index' -and $null -eq $current.PSObject.Members[$memberName]
        switch ($step.op) {
            'get' {
                if ($isStatic) { $current = $current::$memberName } else { $current = $current.$memberName }
            }
            'call' {
                $method = $null
                if ($isStatic) { $method = $current::$memberName } else { $method = $current.$memberName }
                if ($null -eq $method) { throw "no method '$memberName' on $($current.GetType().FullName)" }
                $current = $method.Invoke($stepArgs.ToArray())
            }
            'index' { $current = $current[$stepArgs[0]] }
            'set' {
                if ($isStatic) { $current::$memberName = $stepArgs[0] } else { $current.$memberName = $stepArgs[0] }
            }
        }
    }

    switch ($requestData.action) {
        'none' { @{ t = 'null' } }
        'json' { @{ t = 'json'; v = (ConvertTo-Json -InputObject $current -Depth $requestData.depth -Compress) } }
        'items' {
            $items = [System.Collections.Generic.List[object]]::new()
            foreach ($item in $current) { $items.Add((ConvertTo-JsPwshBridgeValue $item)) }
            @{ t = 'items'; items = $items }
        }
        default { ConvertTo-JsPwshBridgeValue $current }
    }
}
catch {
    @{ t = 'error'; message = "$_" }
}

$writes = [System.Collections.Generic.List[object]]::new()
foreach ($globalEntry in $global:js.Clone().GetEnumerator()) {
    $globalName = $globalEntry.Key
    $globalValue = $globalEntry.Value
    if ($global:JsPwshBridgeSent.ContainsKey($globalName) -and (Test-JsPwshBridgeSameValue $globalValue $global:JsPwshBridgeSent[$globalName])) { continue }
    $global:JsPwshBridgeSent[$globalName] = $globalValue
    $writes.Add(@{ name = $globalName; value = (ConvertTo-JsPwshBridgeValue $globalValue) })
}
if ($writes.Count -gt 0) { $response.writes = $writes }

# Depth 4 covers the deepest response: response -> writes -> entry -> reference.
ConvertTo-Json -InputObject $response -Depth 4 -Compress
