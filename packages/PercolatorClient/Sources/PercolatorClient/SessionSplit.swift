import PercolatorProtocol

/// One session's local split on iOS (#1263): which tab each half shows, the right half's share of the width, whether it
/// is shown, and whether the person closed it. Client only: the daemon layout (and the Mac) never sees it. Rules: PercolatorUI
/// `WorkspacePresentation`/`WorkspaceSplitGeometry`. Tolerant: each field that doesn't read falls back alone.
public struct SessionSplit: Codable, Equatable, Sendable {
    /// Nil until the person shows or hides it: the width decides (`WorkspaceWidth.isWide`).
    public var isShown: Bool?
    public var left: Surface?
    public var right: Surface?
    /// The right half's share of the workspace width; nil = the default (`WorkspaceSplitGeometry.defaultRightFraction`).
    public var rightFraction: Double?
    /// The person closed the split in this session: a reveal (#67) only dots the tab until a split is opened by hand.
    public var userClosed: Bool

    public init(
        isShown: Bool? = nil, left: Surface? = nil, right: Surface? = nil, rightFraction: Double? = nil, userClosed: Bool = false
    ) {
        self.isShown = isShown
        self.left = left
        self.right = right
        self.rightFraction = rightFraction
        self.userClosed = userClosed
    }

    /// Nothing set: not stored.
    public var isEmpty: Bool { self == SessionSplit() }

    private enum CodingKeys: String, CodingKey { case isShown, left, right, rightFraction, userClosed }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isShown = (try? container.decodeIfPresent(Bool.self, forKey: .isShown)) ?? nil
        left = (try? container.decodeIfPresent(Surface.self, forKey: .left)) ?? nil
        right = (try? container.decodeIfPresent(Surface.self, forKey: .right)) ?? nil
        let fraction = (try? container.decodeIfPresent(Double.self, forKey: .rightFraction)) ?? nil
        rightFraction = fraction.flatMap { $0.isFinite ? $0 : nil }
        userClosed = (try? container.decodeIfPresent(Bool.self, forKey: .userClosed)) ?? false
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(isShown, forKey: .isShown)
        try container.encodeIfPresent(left, forKey: .left)
        try container.encodeIfPresent(right, forKey: .right)
        try container.encodeIfPresent(rightFraction, forKey: .rightFraction)
        if userClosed { try container.encode(userClosed, forKey: .userClosed) }
    }
}

/// One `splits` entry decoded on its own, so an unreadable one drops alone.
struct TolerantSessionSplit: Decodable {
    let split: SessionSplit?

    init(from decoder: any Decoder) { split = try? SessionSplit(from: decoder) }
}
