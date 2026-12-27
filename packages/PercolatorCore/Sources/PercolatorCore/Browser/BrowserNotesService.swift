import Foundation
import os
import PercolatorProtocol

/// The unsent notes of browser tabs (#1644, ADR 0069): kept here, published to the session's viewers (`browser.notes`) and
/// sent to an agent as one prompt. A tab's notes go with the tab. The person's alone: `RequestHandler` refuses tools and
/// unverified callers before this.
actor BrowserNotesService {
    /// Puts a picture in the agent's attachments.
    typealias Attach = @Sendable (_ picture: Data, _ name: String, _ type: String, _ agent: AgentID) async throws -> AttachmentInfo
    /// The ordinary prompt path.
    typealias Prompt = @Sendable (AgentPromptParams, PromptNotes) async throws -> Void

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "browser-notes")

    private let queue = DispatchSerialQueue(label: "dev.percolator.browser-notes", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let disk: BrowserNotesStore
    private let store: StateStore
    private let hub: EventHub
    private let hubCapacity: Int
    private let browser: BrowserService
    private let attach: Attach
    private let prompt: Prompt

    private var tabs: [BrowserTabID: BrowserNotesStore.Tab] = [:]
    /// Tabs whose notes are on their way to an agent: a second send would send them twice.
    private var sending: Set<BrowserTabID> = []
    /// The stored notes couldn't be read, all or those of `unreadableTabs`: nothing is added there, so none is written over.
    private var isUnreadable = false
    private var unreadableTabs: Set<BrowserTabID> = []
    private var started = false
    private var follow: Task<Void, Never>?

    init(
        disk: BrowserNotesStore, store: StateStore, hub: EventHub, browser: BrowserService, attach: @escaping Attach, prompt: @escaping Prompt,
        hubCapacity: Int = EventHub.defaultCapacity
    ) {
        self.hubCapacity = hubCapacity
        self.disk = disk
        self.store = store
        self.hub = hub
        self.browser = browser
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
            await store.setBrowserNoteCounts(tabs.mapValues(\.entries.count), except: unreadableTabs)
        } catch {
            isUnreadable = true
            Self.logger.error("Couldn't read the page notes: \(String(describing: error), privacy: .public)")
        }
        let events = hub.subscribe(capacity: hubCapacity)
        follow = Task { await self.followHub(events) }
    }

    func stop() {
        follow?.cancel()
        follow = nil
    }

    // MARK: Requests

    func list(_ id: BrowserTabID) async throws -> BrowserNotes {
        let session = try await browser.liveTab(id).session
        return notes(of: id, in: session.id)
    }

    func add(_ params: BrowserNoteAddParams) async throws -> PromptNote {
        let id = params.tabID
        let text = try Self.checked(params.text)
        let session = try await browser.liveTab(id).session
        try checkRoom(id)
        let noted = try await browser.noteElement(params.query, in: id)
        // Others may have come in, or the tab gone, meanwhile.
        _ = try await browser.liveTab(id)
        try checkRoom(id)
        let note = PromptNote(id: UUID().uuidString.lowercased(), text: text, target: .element(noted.element), view: noted.view)
        let picture = try disk.writePicture(noted.picture.data, type: noted.picture.type, of: id)
        do {
            try commit(id, session: session.id) { $0.append(BrowserNotesStore.Entry(note: note, picture: picture)) }
        } catch {
            dropUnusedPictures(id)
            throw error
        }
        guard await publish(id, in: session.id) else {
            drop(id)
            throw BrowserService.noSuchTab(id)
        }
        return note
    }

    func edit(_ params: BrowserNoteEditParams) async throws {
        let text = try Self.checked(params.text)
        try await change(params.tabID) { entries in
            guard let index = entries.firstIndex(where: { $0.note.id == params.id }) else { throw Self.noSuchNote }
            entries[index].note.text = text
        }
    }

    func remove(_ target: BrowserNoteTarget) async throws {
        try await change(target.tabID) { entries in
            guard let index = entries.firstIndex(where: { $0.note.id == target.id }) else { throw Self.noSuchNote }
            entries.remove(at: index)
        }
    }

    func clear(_ id: BrowserTabID) async throws {
        try await change(id) { $0 = [] }
    }

    func setAgent(_ params: BrowserNoteAgentParams) async throws {
        let session = try await browser.liveTab(params.tabID).session
        if let agent = params.agentID, !session.agents.contains(where: { $0.id == agent }) {
            throw ProtocolError(code: .notFound, message: "No such agent \(agent)")
        }
        try await store.setBrowserNotesAgent(params.agentID, of: params.tabID)
    }

    /// Every note of the tab as one prompt. The notes stay until the agent or its queue has the prompt, so a failure (or a
    /// crash) loses none; then those sent go, except one edited meanwhile, and any added meanwhile stay.
    func send(_ params: BrowserNoteSendParams) async throws {
        let id = params.tabID
        guard sending.insert(id).inserted else {
            throw ProtocolError(code: .invalidRequest, message: "These notes are already being sent")
        }
        defer { sending.remove(id) }
        let (session, tab) = try await browser.liveTab(id)
        let message = params.message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard message.utf8.count <= PromptNotes.maxMessageBytes else {
            throw ProtocolError(code: .invalidRequest, message: "The message is too long")
        }
        let sent = tabs[id]?.entries ?? []
        guard !sent.isEmpty else { throw ProtocolError(code: .invalidRequest, message: "There are no notes to send") }
        guard !message.isEmpty || sent.contains(where: { !$0.note.text.isEmpty }) else {
            throw ProtocolError(code: .invalidRequest, message: "Write something in a note or in the message first")
        }
        guard let agent = tab.noteRecipient(among: session.agents, lastViewed: params.lastViewed) else {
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
                    let name = "page-\(number).\(picture.type == "image/jpeg" ? "jpg" : "png")"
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
                agentID: agent, text: PageNotesPrompt.text(structured), attachments: attachments.isEmpty ? nil : attachments,
                delivery: params.delivery),
            structured)
        do {
            try await change(id) { entries in entries.removeAll(where: sent.contains) }
        } catch {
            // Sent all the same: an error here would have the person send them again.
            Self.logger.error("Couldn't clear sent notes of \(id.description, privacy: .public): \(String(describing: error), privacy: .public)")
        }
    }

    // MARK: State

    private static let noSuchNote = ProtocolError(code: .notFound, message: "No such note")

    private static func checked(_ text: String) throws -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.count <= PromptNote.maxTextBytes else {
            throw ProtocolError(code: .invalidRequest, message: "A note holds at most \(PromptNote.maxTextBytes) bytes of text")
        }
        return text
    }

    private func checkRoom(_ id: BrowserTabID) throws {
        guard !isUnreadable, !unreadableTabs.contains(id) else { throw ProtocolError(code: .internalError, message: "The saved notes can't be read") }
        guard (tabs[id]?.entries.count ?? 0) < PromptNotes.maxNotes else {
            throw ProtocolError(code: .invalidRequest, message: "A browser tab holds at most \(PromptNotes.maxNotes) notes")
        }
    }

    private func notes(of id: BrowserTabID, in session: SessionID) -> BrowserNotes {
        BrowserNotes(sessionID: session, tabID: id, notes: tabs[id]?.entries.map(\.note) ?? [])
    }

    private func change(_ id: BrowserTabID, _ body: (inout [BrowserNotesStore.Entry]) throws -> Void) async throws {
        let session = try await browser.liveTab(id).session
        let before = tabs[id]?.entries
        try commit(id, session: session.id, body)
        guard tabs[id]?.entries != before else { return }
        dropUnusedPictures(id)
        _ = await publish(id, in: session.id)
    }

    /// Saved first: a change that can't be saved didn't happen.
    private func commit(_ id: BrowserTabID, session: SessionID, _ body: (inout [BrowserNotesStore.Entry]) throws -> Void) throws {
        let before = tabs[id]?.entries ?? []
        var entries = before
        try body(&entries)
        guard entries != before else { return }
        let tab = BrowserNotesStore.Tab(session: session, entries: entries)
        try disk.save(tab, of: id)
        tabs[id] = entries.isEmpty ? nil : tab
    }

    private func dropUnusedPictures(_ id: BrowserTabID) {
        disk.keepPictures(Set(tabs[id]?.entries.compactMap(\.picture?.hash) ?? []), of: id)
    }

    /// The tab's count, then the notes to its viewers; false when the tab is gone.
    private func publish(_ id: BrowserTabID, in session: SessionID) async -> Bool {
        guard await store.setBrowserNoteCount(tabs[id]?.entries.count ?? 0, of: id) else { return false }
        await store.publishNotice(.browserNotes(notes(of: id, in: session)))
        return true
    }

    private func drop(_ id: BrowserTabID) {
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
        for id in Array(tabs.keys) where await store.session(containingBrowserTab: id) == nil { drop(id) }
    }
}
