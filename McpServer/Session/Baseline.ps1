$global:PwrAgentVariableBaseline = [System.Collections.Generic.HashSet[string]]::new(
    [string[]]@(Get-Variable -Scope Global | ForEach-Object Name),
    [System.StringComparer]::OrdinalIgnoreCase)
$global:PwrAgentFunctionBaseline = [System.Collections.Generic.HashSet[string]]::new(
    [string[]]@(Get-ChildItem Function: | ForEach-Object Name),
    [System.StringComparer]::OrdinalIgnoreCase)
