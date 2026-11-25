import Darwin
import Foundation
import PercolatorProtocol

/// Checks a `remote.configure` request against the current config before anything is written or applied.
enum RemoteConfigValidator {
    /// The resolved config after applying `params` to `current`, or a `ProtocolError(.invalidRequest)` naming the problem.
    /// Turning on with nothing configured and nothing chosen takes `defaultNetworks` (#967: Tailscale + the current LANs).
    static func resolve(
        _ params: RemoteConfigureParams, over current: ResolvedRemote, defaultNetworks: [String] = []
    ) throws -> ResolvedRemote {
        var result = current
        if let port = params.port {
            guard port >= 1 else { throw invalid("port must be 1-65535") }
            result.port = port
        }
        if let bind = params.bind {
            var seen = Set<String>()
            var normalised: [String] = []
            for entry in bind {
                guard let address = normalise(entry) else { throw invalid("'\(entry)' is not an IP address") }
                if isWildcard(address), params.allInterfaces != true {
                    throw invalid("'\(entry)' listens on every interface; pass allInterfaces to confirm")
                }
                if seen.insert(address).inserted { normalised.append(address) }
            }
            result.bind = normalised
        }
        if let networks = params.networks {
            var normalised: [String] = []
            for entry in networks {
                guard let network = RemoteNetwork.canonical(entry) else {
                    throw invalid("'\(entry)' is not a network (tailscale or a subnet like 10.0.0.0/24)")
                }
                if !normalised.contains(network) { normalised.append(network) }
            }
            result.networks = normalised
        }
        if let enabled = params.enabled { result.enabled = enabled }
        if params.enabled == true, !current.enabled, params.bind == nil, params.networks == nil, result.bind.isEmpty,
           result.networks.isEmpty {
            result.networks = defaultNetworks
        }
        if let invitationOnly = params.invitationOnly { result.invitationOnly = invitationOnly }
        if result.enabled, result.bind.isEmpty, result.networks.isEmpty {
            throw invalid("choose at least one network before turning remote access on")
        }
        if result.enabled, result.bind.contains(where: isWildcard), params.allInterfaces != true,
           !(current.enabled && current.bind == result.bind) {
            throw invalid("listening on every interface needs allInterfaces to confirm")
        }
        return result
    }

    /// True for the addresses that listen on every interface (`RemoteNetwork.isEveryInterface`, the rule the Mac pane
    /// shares), on this validator's own parse of the literal.
    static func isWildcard(_ address: String) -> Bool {
        normalise(address).map(RemoteNetwork.isEveryInterface) ?? false
    }

    /// The canonical form of an IPv4 or IPv6 literal (brackets allowed, no zone id), or nil when it isn't one.
    private static func normalise(_ entry: String) -> String? {
        var text = entry
        if text.hasPrefix("[") && text.hasSuffix("]") {
            text = String(text.dropFirst().dropLast())
            // Brackets belong to IPv6 literals only.
            var probe = in6_addr()
            guard inet_pton(AF_INET6, text, &probe) == 1 else { return nil }
        }
        // Printable ASCII only, and no '%': this libc's inet_pton accepts a zone id, which a bind address must not carry.
        guard !text.isEmpty, text.utf8.allSatisfy({ $0 > 0x20 && $0 < 0x7F && $0 != UInt8(ascii: "%") }) else { return nil }
        var v4 = in_addr()
        if inet_pton(AF_INET, text, &v4) == 1 { return render(AF_INET, &v4, INET_ADDRSTRLEN) }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, text, &v6) == 1 { return render(AF_INET6, &v6, INET6_ADDRSTRLEN) }
        return nil
    }

    private static func render(_ family: Int32, _ address: UnsafeRawPointer, _ length: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(length))
        guard inet_ntop(family, address, &buffer, socklen_t(length)) != nil else { return nil }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func invalid(_ message: String) -> ProtocolError {
        ProtocolError(code: .invalidRequest, message: message)
    }
}
