import CoreGraphics
import Foundation
import PercolatorProtocol

/// The app on the device a simulator tab shows, as its notes see it (#1648). The whole screen's controls come with one
/// `simulator.uiTree` (which needs this client's hold on the device); looks are answered from the last one, by the rules the
/// daemon takes the note with (`SimulatorUITree`).
@MainActor
final class SimulatorNotesTab: NotesTab {
    private struct Screen {
        let udid: String
        let tree: SimulatorUITree
    }

    private let key: SimulatorTabKey
    private let source: any SimulatorNotesSource
    private var screen: Screen?
    /// The one read before it.
    private var earlier: SimulatorUITree?
    /// Of the reads started and of the one `screen` came from: an older answer never replaces a newer one.
    private var started = 0
    private var shown = 0

    init(key: SimulatorTabKey, source: any SimulatorNotesSource) {
        self.key = key
        self.source = source
    }

    private var simulatorTab: SimulatorTab? { session?.simulatorTabs?.first { $0.id == key.tab } }
    private var udid: String? { simulatorTab?.udid }
    private var target: SimulatorNotesTarget { SimulatorNotesTarget(sessionID: key.session, tabID: key.tab) }

    var sessionID: SessionID { key.session }
    var session: Session? { source.session(key.session) }
    var tab: (any NotedTab)? { simulatorTab }
    var isOnApp: Bool { true }
    var linkGeneration: Int { source.linkGeneration }
    var place: String? { simulatorTab.map { $0.udid ?? "" } }
    func isSamePlace(_ one: String, _ other: String) -> Bool { one == other }
    var looksAreLocal: Bool { true }

    func changes() -> AsyncStream<[PromptNote]> { source.simulatorNotesEvents(for: key.tab).newest(\.notes) }
    func list() async throws -> [PromptNote] { try await source.simulatorNotes(of: target).notes }

    func add(_ query: NoteQuery) async throws -> PromptNote {
        guard let udid else { throw Self.noDevice }
        var picked: AppControl?
        let point: CGPoint
        switch query {
        case .point(let at): point = at
        case .found(let target), .move(_, let target, _):
            if case .control(let control) = target { picked = control }
            point = target.frame.map { CGPoint(x: $0.midX, y: $0.midY) } ?? .zero
        }
        return try await source.addSimulatorNote(SimulatorNoteAddParams(
            sessionID: key.session, tabID: key.tab, udid: udid, x: Self.unit(point.x), y: Self.unit(point.y), control: picked, text: ""))
    }

    private static func unit(_ value: CGFloat) -> Double { Double(min(max(value, 0), 1)) }

    func edit(_ id: String, text: String) async throws {
        try await source.editSimulatorNote(SimulatorNoteEditParams(sessionID: key.session, tabID: key.tab, id: id, text: text))
    }
    func remove(_ id: String) async throws {
        try await source.removeSimulatorNote(SimulatorNoteTarget(sessionID: key.session, tabID: key.tab, id: id))
    }
    func setAgent(_ agent: AgentID) async throws {
        try await source.setSimulatorNotesAgent(SimulatorNoteAgentParams(sessionID: key.session, tabID: key.tab, agentID: agent))
    }
    func send(message: String?, lastViewed: AgentID?, delivery: PromptDelivery) async throws {
        try await source.sendSimulatorNotes(SimulatorNoteSendParams(
            sessionID: key.session, tabID: key.tab, message: message, lastViewed: lastViewed, delivery: delivery))
    }

    private static let noDevice = ProtocolError(code: .simulatorNotAttached, message: "Choose a simulator first")

    /// The screen as it is now.
    private func read() async throws -> SimulatorUITree {
        guard let udid else { throw Self.noDevice }
        started += 1
        let number = started
        let tree = try await source.simulatorUITree(SimulatorDeviceParams(sessionID: key.session, udid: udid))
        if number > shown, udid == self.udid {
            earlier = screen.flatMap { $0.udid == udid ? $0.tree : nil }
            (shown, screen) = (number, Screen(udid: udid, tree: tree))
        }
        return tree
    }

    /// The last one read, when it is of this device.
    private func known() async throws -> SimulatorUITree {
        if let screen, screen.udid == udid { return screen.tree }
        return try await read()
    }

    func find(_ query: NoteQuery, for look: NoteLook) async throws -> NoteFound {
        // A finger took what is there now, not what was a second ago.
        let tree = look == .tap ? try await read() : try await known()
        let found: AppControl? = switch query {
        case .point(let point):
            tree.control(atX: point.x, y: point.y) ?? (look == .tap ? tree.spot(atX: point.x, y: point.y) : nil)
        case .found(let target): Self.control(target).flatMap { tree.follow($0, from: earlier) }
        case .move(let move, let target, let point):
            Self.control(target).flatMap { tree.follow($0, from: earlier) }.flatMap { now in
                switch move {
                case .parent: tree.larger(than: now)
                case .child: tree.smaller(than: now, x: point.map { Double($0.x) }, y: point.map { Double($0.y) })
                }
            }
        }
        return NoteFound(target: found.map(PromptNoteTarget.control))
    }

    private static func control(_ target: PromptNoteTarget) -> AppControl? {
        if case .control(let control) = target { control } else { nil }
    }

    func isHere(_ note: PromptNote) -> Bool { note.screen != nil && note.screen?.udid == udid }

    /// Reads the screen also without notes: the highlight follows it.
    func places(of notes: [PromptNote]) async -> [String: PromptNoteTarget?] {
        guard let tree = try? await read() else { return [:] }
        let mark = notes.contains { $0.screen?.mark != nil } ? tree.mark : nil
        var places: [String: PromptNoteTarget?] = [:]
        for note in notes {
            guard let control = Self.control(note.target) else { continue }
            let now = note.screen?.mark.map { $0 == mark ? control : nil } ?? tree.find(control)
            places[note.id] = .some(now.map(PromptNoteTarget.control))
        }
        return places
    }
}
