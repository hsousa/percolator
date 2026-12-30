import Foundation

/// Where an agent acts on a browser page (#1682): the cursor clients draw over it, never part of the page. A position is a
/// fraction of the part of the page on screen (0...1, top left), so it holds at any page zoom and any size a viewer draws at.
public struct BrowserAgentPointer: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable, CaseIterable {
        /// Goes there, before a click.
        case move
        case click
        case scroll
    }

    /// How long a client's cursor takes to a new place.
    public static let glide: Duration = .milliseconds(250)
    /// How long the daemon holds a `move` to a new place back: the glide, and the way to the client.
    public static let arrival: Duration = .milliseconds(300)
    /// Closer than this on both axes is the same place: nothing glides, nothing waits.
    static let nearby = 0.004

    public var kind: Kind
    public var x: Double
    public var y: Double

    /// Clamped into the page; nil when a position isn't finite.
    public init?(kind: Kind, x: Double, y: Double) {
        guard x.isFinite, y.isFinite else { return nil }
        self.kind = kind
        self.x = min(max(x, 0), 1)
        self.y = min(max(y, 0), 1)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let (x, y) = (try container.decode(Double.self, forKey: .x), try container.decode(Double.self, forKey: .y))
        guard let pointer = Self(kind: try container.decode(Kind.self, forKey: .kind), x: x, y: y) else {
            throw DecodingError.dataCorruptedError(forKey: .x, in: container, debugDescription: "A pointer's position is finite")
        }
        self = pointer
    }

    public func isNear(_ other: BrowserAgentPointer) -> Bool {
        abs(x - other.x) <= Self.nearby && abs(y - other.y) <= Self.nearby
    }
}

/// `browser.agentPointer` (263, #1682): an agent is about to act there. One-shot, no state: nothing is replayed. Sent while a
/// client shows the page; remote clients need the session's topic, tools and unverified local callers never get it.
public struct BrowserAgentPointerEvent: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var tabID: BrowserTabID
    public var pointer: BrowserAgentPointer

    public init(sessionID: SessionID, tabID: BrowserTabID, pointer: BrowserAgentPointer) {
        self.sessionID = sessionID
        self.tabID = tabID
        self.pointer = pointer
    }
}
