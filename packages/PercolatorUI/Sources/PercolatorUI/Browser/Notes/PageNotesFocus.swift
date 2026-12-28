/// How a tab's page view and its notes reach each other: who gets the keys, per request.
public struct PageNotesFocus: Equatable, Sendable {
    public var page = 0
    public var message = 0

    public init() {}
}

/// Tells a page view when it should take the keys: notes mode began, or its editor closed.
@MainActor public final class PageNotesFocusFollower {
    private var seen = 0

    public init() {}

    public func start(at requests: Int) { seen = requests }

    public func takes(_ requests: Int, entered: Bool) -> Bool {
        defer { seen = requests }
        return entered || requests != seen
    }
}
