function Protect-PwrAgentSecret {
    <#
    .SYNOPSIS
        Redact credential-shaped text before it is written to disk.

    .DESCRIPTION
        Skipping a variable called $apiToken is not enough, and measuring that
        was the point: the context log stores the COMMAND text of every call, so
        the literal that set the variable persists even when the variable does
        not. A test asserting the secret was absent from the saved file found it
        present.

        Two passes:

        - An assignment or parameter whose NAME suggests a secret keeps its
          shape and loses its value, so the log still reads as the command that
          ran.
        - Text shaped like a known credential is redacted wherever it appears,
          whatever it is called - which is the only defence against a secret
          held under an innocent name.

        This is a reduction in exposure, not a guarantee. A command whose OUTPUT
        contains a credential still persists it: output is an object graph, not
        text, and walking it for secrets would be a different and much larger
        claim than this makes. Do not print credentials.
    #>
    [CmdletBinding()]
    param([string]$Text)

    if ([string]::IsNullOrEmpty($Text)) { return $Text }

    # A numeric value is a count, not a credential. Without this, '$inputTokens
    # = "13682"' is redacted as a secret - a false positive that matters here,
    # where token counts are discussed constantly, and one that costs log
    # fidelity for no security gain.
    $redactValue = {
        param($m)
        $value = $m.Groups[3].Value
        if ($value -match '^\s*$' -or $value -match '^[\d.,\s]+$') { return $m.Value }
        '{0}{1}<redacted>{1}' -f $m.Groups[1].Value, $m.Groups[2].Value
    }

    $named = '(?i)(\$\w*(?:password|passwd|secret|token|apikey|api_key|credential|privatekey)\w*\s*=\s*)(["''])([^"'']*)\2'
    $Text = [regex]::Replace($Text, $named, $redactValue)

    $param = '(?i)(-(?:Password|Token|ApiKey|Secret|Credential|NuGetApiKey)\s+)(["''])([^"'']*)\2'
    $Text = [regex]::Replace($Text, $param, $redactValue)

    # Shapes, not names. Deliberately conservative: each needs a distinctive
    # prefix and a length no ordinary identifier reaches.
    $shapes = @(
        'gh[pousr]_[A-Za-z0-9]{20,}'              # GitHub tokens
        'github_pat_[A-Za-z0-9_]{20,}'
        'sk-[A-Za-z0-9_-]{20,}'                   # OpenAI-style
        'xox[baprs]-[A-Za-z0-9-]{10,}'            # Slack
        'eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}'  # JWT
        'AKIA[0-9A-Z]{16}'                        # AWS access key id
    )
    foreach ($shape in $shapes) {
        $Text = [regex]::Replace($Text, $shape, '<redacted>')
    }

    $Text
}
