import Foundation
@testable import PercolatorProtocol

/// Version 162's message field pins (#1131): 161's plus `DevicePush.lastSentAt|lastResult|lastError`, `PushTestParams`
/// and `PushTestResult`.
extension WireSurfaceTests {
    static let messageFieldSurfaces162: [String: [String]] = messageFieldSurfaces161.merging([
        "DevicePush": ["kinds", "lastError", "lastResult", "lastSentAt", "muted", "registered"],
        "PushTestParams": ["deviceID"],
        "PushTestResult": ["deviceID", "error", "outcome"],
    ]) { _, added in added }

    /// The keys of 162's new and changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields162() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let push = DevicePush(
            registered: true, kinds: [.waiting], muted: true, lastSentAt: Date(timeIntervalSince1970: 0), lastResult: .relayError,
            lastError: "HTTP 500")
        let params = PushTestParams(deviceID: "d-1")
        let result = PushTestResult(deviceID: "d-1", outcome: .relayError, error: "HTTP 500")
        return try ["DevicePush": keys(push), "PushTestParams": keys(params), "PushTestResult": keys(result)]
    }
}
