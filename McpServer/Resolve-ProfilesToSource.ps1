function Resolve-ProfilesToSource {
    # pwsh's own chain, in pwsh's order, so the session gets the same
    # environment a human gets. Do NOT shortcut to one path:
    # CurrentUserAllHosts is a near-empty shim here while the real
    # setup lives in CurrentUserCurrentHost, so preferring a single
    # path left this session with no environment and no error to say so.
    if ($script:ComputerName) { return Resolve-RemoteProfilesToSource }
    if ($script:NoProfile) { return @() }
    if ($script:ProfilePath) { return @($script:ProfilePath) }
    $chain = @(
        $PROFILE.AllUsersAllHosts
        $PROFILE.AllUsersCurrentHost
        $PROFILE.CurrentUserAllHosts
        $PROFILE.CurrentUserCurrentHost
    )
    return @($chain | Where-Object { $_ })
}
