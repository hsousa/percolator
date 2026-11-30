import Foundation
@testable import PercolatorProtocol

/// Version 156's message field pins (#1101): 155's unchanged (`SlotJob.toolUseID` is pinned in `SlotsWireTests`).
extension WireSurfaceTests {
    static let messageFieldSurfaces156: [String: [String]] = messageFieldSurfaces155

    /// The keys of 156's pinned types (merged into `currentVersionMatchesItsPinnedMessageFields`): none new.
    static func messageFields156() throws -> [String: [String]] { [:] }
}
