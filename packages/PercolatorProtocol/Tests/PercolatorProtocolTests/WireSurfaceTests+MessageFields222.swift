import Foundation
@testable import PercolatorProtocol

/// Version 222's message field pins (#1516): 219's (220 and 221 added none) plus `PanelOverrides.host` and `HostPanelOverrides`.
extension WireSurfaceTests {
    static let messageFieldSurfaces222: [String: [String]] = messageFieldSurfaces219.merging([
        "PanelOverrides": ["every", "host", "props", "refresh"],
        "HostPanelOverrides": ["every", "props", "refresh"],
    ]) { $1 }

    /// The keys of 222's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields222() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let values: [String: [String: JSONValue]] = ["n": ["p": .string("a")]]
        let host = HostPanelOverrides(refresh: ["p": .always], every: ["p": 30], props: values)
        let overrides = PanelOverrides(refresh: ["p": .always], every: ["p": 30], props: values, host: host)
        return try ["PanelOverrides": keys(overrides), "HostPanelOverrides": keys(host)]
    }
}
