import Foundation
@testable import PercolatorProtocol

/// Version 158's message field pins (#1125): 156's plus `Device.push`, `DevicePush` and `PushRegisterParams`.
extension WireSurfaceTests {
    static let messageFieldSurfaces158: [String: [String]] = messageFieldSurfaces156.merging([
        "Device": ["addedAt", "connected", "id", "isCurrent", "kind", "lastSeen", "name", "publicKey", "push"],
        "DevicePush": ["kinds", "muted", "registered"],
        "PushRegisterParams": ["id", "key", "kinds", "muted", "relay"],
    ]) { _, added in added }

    /// The keys of 158's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields158() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let push = DevicePush(registered: true, kinds: [.waiting], muted: true)
        let device = Device(
            id: "d-1", name: "n", publicKey: "k", addedAt: Date(timeIntervalSince1970: 0), lastSeen: Date(timeIntervalSince1970: 1),
            connected: true, isCurrent: true, kind: .ios, push: push)
        let register = PushRegisterParams(relay: "https://r", id: "i", key: "k", kinds: [.waiting], muted: true)
        return try ["Device": keys(device), "DevicePush": keys(push), "PushRegisterParams": keys(register)]
    }
}
