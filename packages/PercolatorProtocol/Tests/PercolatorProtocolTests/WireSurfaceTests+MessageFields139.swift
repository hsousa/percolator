import Foundation
@testable import PercolatorProtocol

/// Version 139's message field pins (#967): 138's plus `RemoteStatus.networks`, `RemoteConfigureParams.networks` and
/// `RemoteInterface.subnet` (the three types pinned whole from here on).
extension WireSurfaceTests {
    static let messageFieldSurfaces139: [String: [String]] = messageFieldSurfaces138.merging([
        "RemoteStatus": [
            "bind", "bindFailures", "connections", "enabled", "failure", "hostKey", "invitation", "invitationOnly", "listening", "networks",
            "pendingPairing", "port",
        ],
        "RemoteConfigureParams": ["allInterfaces", "bind", "enabled", "invitationOnly", "networks", "port"],
        "RemoteInterface": ["address", "kind", "label", "name", "subnet"],
    ]) { _, added in added }

    /// The keys of 139's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields139() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let date = Date(timeIntervalSince1970: 0)
        let status = RemoteStatus(
            enabled: true, listening: ["10.0.0.2:7777"], failure: "f", connections: 1,
            pendingPairing: PairingInfo(id: "p", code: "123456", deviceName: "d", expiresAt: date),
            invitation: Invitation(id: "i", link: "percolator://pair", urls: [], hostKey: "k", expiresAt: date), invitationOnly: true,
            bind: ["10.0.0.2"],
            port: 7777, bindFailures: ["10.0.0.3": "x"], hostKey: "k", networks: ["tailscale", "10.0.0.0/24"]
        )
        return [
            "RemoteStatus": try keys(status),
            "RemoteConfigureParams": try keys(RemoteConfigureParams(
                enabled: true, bind: [], port: 7777, invitationOnly: true, allInterfaces: true, networks: ["tailscale"]
            )),
            "RemoteInterface": try keys(RemoteInterface(name: "en0", address: "10.0.0.2", label: "Wi-Fi (en0)", kind: .wifi, subnet: "10.0.0.0/24")),
        ]
    }
}
