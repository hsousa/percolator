import Foundation

/// `session.visible` (#728): every session this connection shows now (replaces the last set; empty = none). Added in 102.
public struct SessionVisibleParams: Codable, Hashable, Sendable {
    public var sessionIDs: [SessionID]
    public init(sessionIDs: [SessionID]) { self.sessionIDs = sessionIDs }
}
