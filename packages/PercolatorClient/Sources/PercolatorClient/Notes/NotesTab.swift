import CoreGraphics
import Foundation
import PercolatorProtocol

public typealias NoteMove = PageElementQuery.Move

/// What a `TabNotesModel` looks for.
enum NoteQuery: Equatable, Sendable {
    /// What is at a point, in fractions of what the tab shows.
    case point(CGPoint)
    /// An element found before (`PromptNoteTarget.canBeFound`), where it is now.
    case found(PromptNoteTarget)
    /// The next larger element around `from`, or the next smaller in it (the one under the point).
    case move(NoteMove, from: PromptNoteTarget, under: CGPoint?)
}

enum NoteLook: Sendable {
    /// The pointer rests there: a newer one may replace it.
    case hover
    case keys
    /// A finger: it may also take a spot where there is no element.
    case tap
}

struct NoteFound: Equatable, Sendable {
    /// Nil: nothing there, or it is gone.
    var target: PromptNoteTarget?
    var isSuperseded = false
}

/// One tab as its notes see it: a page, or an app on a simulator.
@MainActor
protocol NotesTab: AnyObject {
    var sessionID: SessionID { get }
    var session: Session? { get }
    /// Nil once it closed.
    var tab: (any NotedTab)? { get }
    var isOnApp: Bool { get }
    /// +1 per daemon link: changes made meanwhile sent this client no event.
    var linkGeneration: Int { get }
    /// What the tab shows (the page, the device); nil once it closed.
    var place: String? { get }
    func isSamePlace(_ one: String, _ other: String) -> Bool
    /// A look costs no request, so the highlight always follows.
    var looksAreLocal: Bool { get }

    func changes() -> AsyncStream<[PromptNote]>
    func list() async throws -> [PromptNote]
    func add(_ query: NoteQuery) async throws -> PromptNote
    func edit(_ id: String, text: String) async throws
    func remove(_ id: String) async throws
    func setAgent(_ agent: AgentID) async throws
    func send(message: String?, lastViewed: AgentID?, delivery: PromptDelivery) async throws

    func find(_ query: NoteQuery, for look: NoteLook) async throws -> NoteFound
    /// Whether the note was taken on what the tab shows now.
    func isHere(_ note: PromptNote) -> Bool
    /// Where the elements of `notes` are now, nil for one that is gone. One that couldn't be looked for is left out.
    func places(of notes: [PromptNote]) async -> [String: PromptNoteTarget?]
}

extension PromptNoteTarget {
    /// In fractions of what the tab shows; a spot has no size. Nil: a kind this build doesn't know.
    public var frame: CGRect? {
        switch self {
        case .element(let element): CGRect(x: element.x, y: element.y, width: element.width, height: element.height)
        case .control(let control): CGRect(x: control.x, y: control.y, width: control.width, height: control.height)
        case .unknown: nil
        }
    }

    /// False: behind something, or scrolled out of view.
    public var isShown: Bool {
        if case .element(let element) = self { element.isShown } else { true }
    }

    /// Whether asking again finds this one wherever it moved.
    var canBeFound: Bool {
        switch self {
        case .element(let element): !element.selector.isEmpty
        case .control(let control): !control.isSpot
        case .unknown: false
        }
    }

    @MainActor func isSame(as other: PromptNoteTarget) -> Bool {
        guard let frame, let others = other.frame else { return false }
        let isInPlace = TabNotesModel.isNear(frame.origin, others.origin)
            && TabNotesModel.isNear(CGPoint(x: frame.width, y: frame.height), CGPoint(x: others.width, y: others.height))
        switch (self, other) {
        case (.element(let one), .element(let two)):
            guard one.selector.isEmpty, two.selector.isEmpty else { return one.selector == two.selector }
            return one.tag == two.tag && isInPlace
        case (.control(let one), .control(let two)):
            return (one.role, one.label, one.identifier) == (two.role, two.label, two.identifier) && one.isSpot == two.isSpot && isInPlace
        default: return false
        }
    }
}

extension AsyncStream where Element: Sendable {
    /// Each element as `transform` makes it. Ends with this stream; ending the result ends this one.
    @MainActor
    func newest<T: Sendable>(_ transform: @escaping @Sendable (Element) -> T) -> AsyncStream<T> {
        let (stream, continuation) = AsyncStream<T>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let task = Task {
            for await element in self { continuation.yield(transform(element)) }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }
}
