import Foundation
@testable import PercolatorProtocol

/// Version 197's message field pins (#1385): 196's plus `terminal.theme`'s params and the terminal memory on a checkout.
extension WireSurfaceTests {
    static let messageFieldSurfaces197: [String: [String]] = messageFieldSurfaces196.merging([
        "TerminalThemeParams": ["background", "foreground", "scheme", "sessionID"],
        "DiskCheckoutUsage": [
            "derivedDataBytes", "disposableBytes", "disposablePaths", "path", "sessionIDs", "simulatorBytes", "slot",
            "terminalMemoryBytes", "vmResultsNotIgnored", "worktreeBytes",
        ],
    ]) { _, added in added }

    /// The keys of 197's new or changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields197() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let session = SessionID(host: HostID(rawValue: "h"), local: "s")
        let checkout = DiskCheckoutUsage(
            path: "/w", sessionIDs: [], slot: .free, worktreeBytes: 0, derivedDataBytes: 0, simulatorBytes: 0, disposableBytes: 0,
            disposablePaths: [], vmResultsNotIgnored: true, terminalMemoryBytes: 1
        )
        return [
            "TerminalThemeParams": try keys(TerminalThemeParams(sessionID: session, scheme: .dark, foreground: "#FFFFFF", background: "#000000")),
            "DiskCheckoutUsage": try keys(checkout),
        ]
    }
}
