import Foundation
@testable import PercolatorProtocol

/// Version 256's message field pins (#1675): 255's plus the memory limit of sleeping browser tabs.
extension WireSurfaceTests {
    static let messageFieldSurfaces256: [String: [String]] = messageFieldSurfaces255.merging([
        "HostSettings": ((messageFieldSurfaces255["HostSettings"] ?? []) + ["browserMemoryLimitAutoGB", "browserMemoryLimitGB"]).sorted(),
    ]) { $1 }

    /// The keys of 256's changed type, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields256() throws -> [String: [String]] {
        let settings = HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true, browserMemoryLimitGB: 4, browserMemoryLimitAutoGB: 8)
        let keys = (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(settings)) as? [String: Any])?.keys.map { $0 } ?? []
        return ["HostSettings": Set(try messageFields254()["HostSettings"] ?? []).union(keys).sorted()]
    }
}
