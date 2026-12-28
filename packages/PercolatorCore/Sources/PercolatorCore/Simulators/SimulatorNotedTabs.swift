import Foundation
import PercolatorProtocol
internal import PercolatorStore

/// Notes on the apps in simulator tabs (#1648, ADR 0069).
struct SimulatorNotedTabs: NotedTabs {
    /// What the person points at, and the connection that holds the device for them.
    struct Query: Sendable {
        var udid: String
        var x: Double
        var y: Double
        /// The control they picked instead of the one at the point; only finds it, its words are never used.
        var control: AppControl?
        var connection: UUID?
    }

    static let maxCaptureAttempts = 3

    let store: StateStore
    let simulators: SimulatorService

    static var kind: String { "simulator" }
    static var pictureName: String { "screen" }
    static func noSuchTab(_ id: SimulatorTabID) -> ProtocolError { ProtocolError(code: .notFound, message: "No such simulator tab \(id)") }
    static func prompt(_ sent: PromptNotes) -> String { PageNotesPrompt.text(sent, subject: .app) }
    static func event(_ notes: [PromptNote], of id: SimulatorTabID, in session: SessionID) -> Event {
        .simulatorNotes(SimulatorNotes(sessionID: session, tabID: id, notes: notes))
    }

    func holder(of id: SimulatorTabID) async -> Session? { await store.session(containingSimulatorTab: id) }

    func live(_ id: SimulatorTabID) async throws -> (session: Session, tab: SimulatorTab) {
        guard let session = await holder(of: id), let tab = session.simulatorTabs?.first(where: { $0.id == id }) else { throw Self.noSuchTab(id) }
        guard session.status != .archived else { throw ProtocolError(code: .invalidRequest, message: "\(session.name) is archived") }
        return (session, tab)
    }

    /// The control under the point (or the picked one, or the spot itself) and the screen around it. The app may scroll or
    /// change while the picture is taken: the screen is read again after it, and once more with a new picture when the control
    /// moved. The control gone by then: `invalidRequest`, since the picture may not show it.
    func capture(_ query: Query, in id: SimulatorTabID) async throws -> NotedTarget {
        guard [query.x, query.y].allSatisfy({ (0...1).contains($0) }) else {
            throw ProtocolError(code: .invalidRequest, message: "A point needs x and y from 0 to 1")
        }
        let (session, tab) = try await live(id)
        guard let udid = tab.udid, udid.caseInsensitiveCompare(query.udid) == .orderedSame else {
            throw ProtocolError(code: .invalidRequest, message: "The tab shows another simulator now. Try again.")
        }
        let device = SimulatorDeviceParams(sessionID: session.id, udid: udid)
        var tree = try await simulators.uiTree(device, connection: query.connection)
        var control = try Self.target(query, in: tree)
        var attempt = 1
        while true {
            let shot = try await simulators.screenshot(
                SimulatorScreenshotParams(sessionID: session.id, udid: udid, attachTo: nil), keepsFullCapture: false)
            let after = try await simulators.uiTree(device, connection: query.connection)
            let now = control.isSpot ? control : after.follow(control, from: tree)
            guard let now, after.isSameApp(as: tree) else {
                throw ProtocolError(code: .invalidRequest, message: "The screen changed while the note was added. Try again.")
            }
            let isStill = (after.width, after.height) == (tree.width, tree.height)
                && (control.isSpot ? after.mark == tree.mark : now.isPlaced(as: control))
            if isStill || attempt == Self.maxCaptureAttempts {
                let name = try? await simulators.list().first { $0.udid.caseInsensitiveCompare(udid) == .orderedSame }?.name
                let screen = DeviceScreen(
                    udid: udid, name: ForeignText.line(name ?? "", max: AppControl.maxNameBytes), width: Double(tree.width),
                    height: Double(tree.height), mark: tree.mark(of: control))
                return NotedTarget(target: .control(control), screen: screen, picture: shot.png, pictureType: "image/png")
            }
            (tree, control) = (after, now)
            attempt += 1
        }
    }

    private static func target(_ query: Query, in tree: SimulatorUITree) throws -> AppControl {
        if let picked = query.control, !picked.isSpot {
            guard let found = tree.follow(picked) else {
                throw ProtocolError(code: .notFound, message: "That control isn't on the screen any more")
            }
            return found
        }
        return tree.control(atX: query.x, y: query.y) ?? tree.spot(atX: query.x, y: query.y)
    }

    func setAgent(_ agent: AgentID?, of id: SimulatorTabID) async throws { try await store.setSimulatorNotesAgent(agent, of: id) }
    func setCount(_ count: Int, of id: SimulatorTabID) async -> Bool { await store.setSimulatorNoteCount(count, of: id) }
    func setCounts(_ counts: [SimulatorTabID: Int], except unreadable: Set<SimulatorTabID>) async {
        await store.setSimulatorNoteCounts(counts, except: unreadable)
    }
}

typealias SimulatorNotesStore = TabNotesStore<SimulatorTabTag>
typealias SimulatorNotesService = TabNotesService<SimulatorNotedTabs>

extension TabNotesStore where Tag == SimulatorTabTag {
    init(database: DaemonDatabase?, root: URL) { self.init(table: .simulator, database: database, root: root) }
}

/// Requests name the tab's session (the one a remote connection's topic was checked for): a tab of another is not found.
extension TabNotesService where Tabs == SimulatorNotedTabs {
    init(
        disk: SimulatorNotesStore, store: StateStore, hub: EventHub, simulators: SimulatorService, attach: @escaping Attach,
        prompt: @escaping Prompt, hubCapacity: Int = EventHub.defaultCapacity
    ) {
        self.init(
            disk: disk, store: store, hub: hub, source: SimulatorNotedTabs(store: store, simulators: simulators), attach: attach, prompt: prompt,
            hubCapacity: hubCapacity)
    }

    private func check(_ id: SimulatorTabID, in session: SessionID) async throws {
        guard try await source.live(id).session.id == session else { throw SimulatorNotedTabs.noSuchTab(id) }
    }

    func list(_ target: SimulatorNotesTarget) async throws -> SimulatorNotes {
        try await check(target.tabID, in: target.sessionID)
        return SimulatorNotes(sessionID: target.sessionID, tabID: target.tabID, notes: try await list(target.tabID))
    }
    func add(_ params: SimulatorNoteAddParams, connection: UUID?) async throws -> PromptNote {
        try await check(params.tabID, in: params.sessionID)
        let query = SimulatorNotedTabs.Query(udid: params.udid, x: params.x, y: params.y, control: params.control, connection: connection)
        return try await add(to: params.tabID, query, text: params.text)
    }
    func edit(_ params: SimulatorNoteEditParams) async throws {
        try await check(params.tabID, in: params.sessionID)
        try await edit(params.id, of: params.tabID, text: params.text)
    }
    func remove(_ target: SimulatorNoteTarget) async throws {
        try await check(target.tabID, in: target.sessionID)
        try await remove(target.id, of: target.tabID)
    }
    func clear(_ target: SimulatorNotesTarget) async throws {
        try await check(target.tabID, in: target.sessionID)
        try await clear(target.tabID)
    }
    func setAgent(_ params: SimulatorNoteAgentParams) async throws {
        try await check(params.tabID, in: params.sessionID)
        try await setAgent(params.agentID, of: params.tabID)
    }
    func send(_ params: SimulatorNoteSendParams) async throws {
        try await check(params.tabID, in: params.sessionID)
        try await send(params.tabID, message: params.message, lastViewed: params.lastViewed, delivery: params.delivery)
    }
}
