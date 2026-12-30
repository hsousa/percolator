import Foundation
@testable import PercolatorProtocol

/// Version 263's message field pins (#1682): 261's plus the agent's cursor on a browser page.
extension WireSurfaceTests {
    static let messageFieldSurfaces263: [String: [String]] = messageFieldSurfaces261.merging([
        "BrowserCdpParams": ["method", "params", "pointer", "reads", "tabID"],
        "BrowserCdpResult": ["error", "result", "waited"],
        "BrowserAgentPointer": ["kind", "x", "y"],
        "BrowserAgentPointerEvent": ["pointer", "sessionID", "tabID"],
    ]) { $1 }

    /// The keys of 263's new and changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields263() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let pointer = BrowserAgentPointer(kind: .click, x: 0.5, y: 0.5)
        return try [
            "BrowserCdpParams": keys(BrowserCdpParams(tabID: browserTab, method: "A.b", params: .object([:]), reads: true, pointer: pointer)),
            "BrowserCdpResult": keys(BrowserCdpResult(result: .object([:]), error: BrowserCdpError(code: 1, message: "m"), waited: true)),
            "BrowserAgentPointer": keys(pointer),
            "BrowserAgentPointerEvent": pointer.map {
                try keys(BrowserAgentPointerEvent(sessionID: SessionID(host: browserTab.host, local: "s"), tabID: browserTab, pointer: $0))
            } ?? [],
        ]
    }
}
