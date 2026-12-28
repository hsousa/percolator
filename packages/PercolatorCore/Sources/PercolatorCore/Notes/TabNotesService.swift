import Foundation
import os
import PercolatorProtocol

/// What differs between the kinds of tabs that take notes (ADR 0069): a page in a browser tab, an app in a simulator tab.
protocol NotedTabs: Sendable {
    associatedtype Tag
    associatedtype Tab: NotedTab
    /// What a new note is about, as the person asked.
    associatedtype Query: Sendable
    typealias ID = QualifiedID<Tag>

    static func noSuchTab(_ id: ID) -> ProtocolError
    /// "browser", in "a browser tab".
    static var kind: String { get }
    /// Attached pictures are `<pictureName>-<n>`.
    static var pictureName: String { get }
    static func prompt(_ sent: PromptNotes) -> String
    static func event(_ notes: [PromptNote], of id: ID, in session: SessionID) -> Event

    /// The session holding the tab, archived or not.
    func holder(of id: ID) async -> Session?
    /// The tab, in a session that isn't archived; else throws.
    func live(_ id: ID) async throws -> (session: Session, tab: Tab)
    func capture(_ query: Query, in id: ID) async throws -> NotedTarget
    func setAgent(_ agent: AgentID?, of id: ID) async throws
    /// False when the tab is gone.
    func setCount(_ count: Int, of id: ID) async -> Bool
    func setCounts(_ counts: [ID: Int], except unreadable: Set<ID>) async
}

/// What a new note is about, and the picture that shows it.
struct NotedTarget: Sendable, Equatable {
    var target: PromptNoteTarget
    var view: PageView?
    var screen: DeviceScreen?
    var picture: Data
    /// `image/png` or `image/jpeg`.
    var pictureType: String
}

/// The unsent notes of one kind of tab (#1644, ADR 0069): kept here, published to the session's viewers and sent to an agent
/// as one prompt. A tab's notes go with the tab. The person's alone: `RequestHandler` refuses tools and
/// unverified callers before this.
actor TabNotesService<Tabs: NotedTabs> {
    typealias ID = Tabs.ID
    typealias Store = TabNotesStore<Tabs.Tag>
    typealias Entry = Store.Entry
    /// Puts a picture in the agent's attachments.
    typealias Attach = @Sendable (_ picture: Data, _ name: String, _ type: String, _ agent: AgentID) async throws -> AttachmentInfo
    /// The ordinary prompt path.
    typealias Prompt = @Sendable (AgentPromptParams, PromptNotes) async throws -> Void

    private let logger = Logger(subsystem: "dev.percolator.daemon", category: "tab-notes")

    private let queue = DispatchSerialQueue(label: "dev.percolator.\(Tabs.kind)-notes", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let disk: Store
    private let store: StateStore
    private let hub: EventHub
    private let hubCapacity: Int
    let source: Tabs
    private let attach: Attach
    private let prompt: Prompt

    private var tabs: [ID: Store.Tab] = [:]
    /// Tabs whose notes are on their way to an agent: a second send would send them twice.
    private var sending: Set<ID> = []
    /// The stored notes couldn't be read, all or those of `unreadableTabs`: nothing is added there, so none is written over.
    private var isUnreadable = false
    private var unreadableTabs: Set<ID> = []
    private var started = false
    private var follow: Task<Void, Never>?

    init(
        disk: Store, store: StateStore, hub: EventHub, source: Tabs, attach: @escaping Attach, prompt: @escaping Prompt,
        hubCapacity: Int = EventHub.defaultCapacity
    ) {
        self.hubCapacity = hubCapacity
        self.disk = disk
        self.store = store
        self.hub = hub
        self.source = source
        self.attach = attach
        self.prompt = prompt
    }

    /// Loads the notes, drops those of tabs that are gone, and follows the tabs. Once, before serving.
    func start() async {
        guard !started else { return }
        started = true
        do {
            (tabs, unreadableTabs) = try disk.load()
            // A session this build couldn't read keeps its notes for the build that can.
            for (id, tab) in tabs where await store.session(tab.session) == nil {
                tabs[id] = nil
                unreadableTabs.insert(id)
            }
            await dropGone()
            disk.sweep(keeping: unreadableTabs.union(tabs.keys))
            // Not when none could be read: the stored counts still keep an agent from closing those tabs.
            await source.setCounts(tabs.mapValues(\.entries.count), except: unreadableTabs)
        } catch {
            isUnreadable = true
            logger.error("Couldn't read the notes of \(Tabs.kind, privacy: .public) tabs: \(String(describing: error), privacy: .public)")
        }
        let events = hub.subscribe(capacity: hubCapacity)
        follow = Task { await self.followHub(events) }
    }

    func stop() {
        follow?.cancel()
        follow = nil
    }

    // MARK: Requests

    func list(_ id: ID) async throws -> [PromptNote] {
        _ = try await source.live(id)
        return notes(of: id)
    }

    func add(to id: ID, _ query: Tabs.Query, text: String) async throws -> PromptNote {
        let text = try Self.checked(text)
        let session = try await source.live(id).session
        try checkRoom(id)
        let noted = try await source.capture(query, in: id)
        // Others may have come in, or the tab gone, meanwhile.
        _ = try await source.live(id)
        try checkRoom(id)
        let note = PromptNote(id: UUID().uuidString.lowercased(), text: text, target: noted.target, view: noted.view, screen: noted.screen)
        let picture = try disk.writePicture(noted.picture, type: noted.pictureType, of: id)
        do {
            try commit(id, session: session.id) { $0.append(Entry(note: note, picture: picture)) }
        } catch {
            dropUnusedPictures(id)
            throw error
        }
        guard await publish(id, in: session.id) else {
            drop(id)
            throw Tabs.noSuchTab(id)
        }
        return note
    }

    func edit(_ note: String, of id: ID, text: String) async throws {
        let text = try Self.checked(text)
        try await change(id) { entries in
            guard let index = entries.firstIndex(where: { $0.note.id == note }) else { throw Self.noSuchNote }
            entries[index].note.text = text
        }
    }

    func remove(_ note: String, of id: ID) async throws {
        try await change(id) { entries in
            guard let index = entries.firstIndex(where: { $0.note.id == note }) else { throw Self.noSuchNote }
            entries.remove(at: index)
        }
    }

    func clear(_ id: ID) async throws {
        try await change(id) { $0 = [] }
    }

    func setAgent(_ agent: AgentID?, of id: ID) async throws {
        let session = try await source.live(id).session
        if let agent, !session.agents.contains(where: { $0.id == agent }) {
            throw ProtocolError(code: .notFound, message: "No such agent \(agent)")
        }
        try await source.setAgent(agent, of: id)
    }

    /// Every note of the tab as one prompt. The notes stay until the agent or its queue has the prompt, so a failure (or a
    /// crash) loses none; then those sent go, except one edited meanwhile, and any added meanwhile stay.
    func send(_ id: ID, message: String?, lastViewed: AgentID?, delivery: PromptDelivery?) async throws {
        guard sending.insert(id).inserted else {
            throw ProtocolError(code: .invalidRequest, message: "These notes are already being sent")
        }
        defer { sending.remove(id) }
        let (session, tab) = try await source.live(id)
        let message = message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard message.utf8.count <= PromptNotes.maxMessageBytes else {
            throw ProtocolError(code: .invalidRequest, message: "The message is too long")
        }
        let sent = tabs[id]?.entries ?? []
        guard !sent.isEmpty else { throw ProtocolError(code: .invalidRequest, message: "There are no notes to send") }
        guard !message.isEmpty || sent.contains(where: { !$0.note.text.isEmpty }) else {
            throw ProtocolError(code: .invalidRequest, message: "Write something in a note or in the message first")
        }
        guard let agent = tab.noteRecipient(among: session.agents, lastViewed: lastViewed) else {
            throw ProtocolError(code: .notFound, message: "Choose an agent to send the notes to")
        }

        var attachments: [PromptAttachment] = []
        var numbers: [String: Int] = [:]
        var notes: [PromptNote] = []
        for entry in sent {
            var note = entry.note
            if let picture = entry.picture {
                if numbers[picture.hash] == nil, let data = disk.picture(picture, of: id) {
                    let number = attachments.count + 1
                    let name = "\(Tabs.pictureName)-\(number).\(picture.type == "image/jpeg" ? "jpg" : "png")"
                    attachments.append(PromptAttachment(number: number, id: try await attach(data, name, picture.type, agent).id))
                    numbers[picture.hash] = number
                }
                note.image = numbers[picture.hash]
            }
            notes.append(note)
        }
        let structured = PromptNotes(message: message.isEmpty ? nil : message, notes: notes)
        try await prompt(
            AgentPromptParams(
                agentID: agent, text: Tabs.prompt(structured), attachments: attachments.isEmpty ? nil : attachments,
                delivery: delivery),
            structured)
        do {
            try await change(id) { entries in entries.removeAll(where: sent.contains) }
        } catch {
            // Sent all the same: an error here would have the person send them again.
            logger.error("Couldn't clear sent notes of \(id.description, privacy: .public): \(String(describing: error), privacy: .public)")
        }
    }

    // MARK: State

    private static var noSuchNote: ProtocolError { ProtocolError(code: .notFound, message: "No such note") }

    private static func checked(_ text: String) throws -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.count <= PromptNote.maxTextBytes else {
            throw ProtocolError(code: .invalidRequest, message: "A note holds at most \(PromptNote.maxTextBytes) bytes of text")
        }
        return text
    }

    private func checkRoom(_ id: ID) throws {
        guard !isUnreadable, !unreadableTabs.contains(id) else { throw ProtocolError(code: .internalError, message: "The saved notes can't be read") }
        guard (tabs[id]?.entries.count ?? 0) < PromptNotes.maxNotes else {
            throw ProtocolError(code: .invalidRequest, message: "A \(Tabs.kind) tab holds at most \(PromptNotes.maxNotes) notes")
        }
    }

    private func notes(of id: ID) -> [PromptNote] { tabs[id]?.entries.map(\.note) ?? [] }

    private func change(_ id: ID, _ body: (inout [Entry]) throws -> Void) async throws {
        let session = try await source.live(id).session
        let before = tabs[id]?.entries
        try commit(id, session: session.id, body)
        guard tabs[id]?.entries != before else { return }
        dropUnusedPictures(id)
        _ = await publish(id, in: session.id)
    }

    /// Saved first: a change that can't be saved didn't happen.
    private func commit(_ id: ID, session: SessionID, _ body: (inout [Entry]) throws -> Void) throws {
        let before = tabs[id]?.entries ?? []
        var entries = before
        try body(&entries)
        guard entries != before else { return }
        let tab = Store.Tab(session: session, entries: entries)
        try disk.save(tab, of: id)
        tabs[id] = entries.isEmpty ? nil : tab
    }

    private func dropUnusedPictures(_ id: ID) {
        disk.keepPictures(Set(tabs[id]?.entries.compactMap(\.picture?.hash) ?? []), of: id)
    }

    /// The tab's count, then the notes to its viewers; false when the tab is gone.
    private func publish(_ id: ID, in session: SessionID) async -> Bool {
        guard await source.setCount(tabs[id]?.entries.count ?? 0, of: id) else { return false }
        await store.publishNotice(Tabs.event(notes(of: id), of: id, in: session))
        return true
    }

    private func drop(_ id: ID) {
        tabs[id] = nil
        disk.remove(id)
    }

    // MARK: Tabs that go

    private func followHub(_ first: AsyncStream<SequencedEvent>) async {
        var events = first
        while !Task.isCancelled {
            await dropGone()
            for await event in events {
                switch event.event {
                case .sessionUpserted(let session) where tabs.values.contains { $0.session == session.id }: await dropGone()
                case .projectRemoved, .sessionRemoved: await dropGone()
                default: break
                }
            }
            // The stream ended: overflow (or the daemon's end).
            guard !Task.isCancelled else { return }
            events = hub.subscribe(capacity: hubCapacity)
        }
    }

    private func dropGone() async {
        for id in Array(tabs.keys) where await source.holder(of: id) == nil { drop(id) }
    }
}
