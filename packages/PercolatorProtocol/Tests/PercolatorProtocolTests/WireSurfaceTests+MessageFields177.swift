import Foundation
@testable import PercolatorProtocol

/// Version 177's message field pins (#1271): 176's unchanged (only request params gained `sessionID`).
extension WireSurfaceTests {
    static let messageFieldSurfaces177: [String: [String]] = messageFieldSurfaces176
}
