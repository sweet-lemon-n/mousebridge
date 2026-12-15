import Network

/// Mouse movement sends many very small frames. Disable Nagle so they are not
/// coalesced into bursts, and keep liveness for silent clients.
func bridgeTCPParameters() -> NWParameters {
    let tcp = NWProtocolTCP.Options()
    tcp.noDelay = true
    tcp.enableKeepalive = true
    tcp.keepaliveIdle = 5
    return NWParameters(tls: nil, tcp: tcp)
}
