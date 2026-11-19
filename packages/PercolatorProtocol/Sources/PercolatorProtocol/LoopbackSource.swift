import Network

/// Pins a loopback dial's local endpoint to the address it dials, any port (#789).
///
/// Without a local endpoint, a Network.framework dial of a loopback listener fails with `EADDRINUSE` once the machine
/// has recently churned through many loopback connections (parallel test lanes): before any socket is bound, and
/// every retry to that listener fails alike, while a BSD `connect()` to the same listener succeeds. With the local
/// address pinned the same dials never failed. Every other destination is left to the system's source selection.
/// `LoopbackSourceTests` flags an `NWConnection` to a loopback literal built from unpinned parameters.
public enum LoopbackSource {
    /// Sets `parameters.requiredLocalEndpoint` when `host` is an IPv4 127/8 or the IPv6 `::1` literal (`[::1]`
    /// brackets allowed); leaves names (`localhost` too: either family) and other addresses alone.
    public static func pin(_ parameters: NWParameters, forHost host: String) {
        guard let address = loopbackAddress(host) else { return }
        parameters.requiredLocalEndpoint = .hostPort(host: address, port: .any)
    }

    /// Plain TCP parameters for dialing `host`, pinned when it is a loopback literal.
    public static func tcpParameters(forHost host: String) -> NWParameters {
        let parameters = NWParameters.tcp
        pin(parameters, forHost: host)
        return parameters
    }

    static func loopbackAddress(_ host: String) -> NWEndpoint.Host? {
        var literal = Substring(host)
        if literal.hasPrefix("["), literal.hasSuffix("]"), literal.count >= 2 { literal = literal.dropFirst().dropLast() }
        // Network's `isLoopback` is 127.0.0.1 only; the repo's loopback rules (`BrowserURL.loopbackHost`) are 127/8.
        if let v4 = IPv4Address(String(literal)), v4.rawValue.first == 127 { return .ipv4(v4) }
        if let v6 = IPv6Address(String(literal)), v6.isLoopback { return .ipv6(v6) }
        return nil
    }
}
