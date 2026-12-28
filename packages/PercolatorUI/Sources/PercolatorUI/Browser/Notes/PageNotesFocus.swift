import PercolatorClient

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

/// Tells a tab's notes once that the tab shows them, whatever replaces the notes meanwhile: `TabNotesModel.setShown` counts.
@MainActor public final class PageNotesShown {
    private var told: TabNotesModel?

    public init() {}

    public func tell(_ notes: TabNotesModel, shown: Bool) {
        let next = shown ? notes : nil
        guard next !== told else { return }
        told?.setShown(false)
        next?.setShown(true)
        told = next
    }
}
