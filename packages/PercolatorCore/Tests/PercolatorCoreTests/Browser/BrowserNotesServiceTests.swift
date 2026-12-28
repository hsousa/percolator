import Foundation
import PercolatorProtocol
import PercolatorStore
import Synchronization
import Testing
@testable import PercolatorCore

/// The notes on a page before they are sent (#1644): kept, limited, sent as one prompt, never lost by a failure.
@Suite(.timeLimit(.minutes(1))) struct BrowserNotesServiceTests {
    typealias Browser = BrowserServiceTests.Rig

    actor Gate {
        private var isOpen = false
        private var waiters: [CheckedContinuation<Void, Never>] = []
        func open() {
            isOpen = true
            for waiter in waiters { waiter.resume() }
            waiters = []
        }
        func wait() async {
            if isOpen { return }
            await withCheckedContinuation { waiters.append($0) }
        }
    }

    /// What the attachment store and the prompt path were given.
    final class Outbox: Sendable {
        struct State {
            var pictures: [Data] = []
            var prompts: [(params: AgentPromptParams, notes: PromptNotes)] = []
            var failsPrompt = false
            var failsPicture = false
            var gate: Gate?
        }
        let state = Mutex(State())
        var prompts: [(params: AgentPromptParams, notes: PromptNotes)] { state.withLock { $0.prompts } }
        var pictures: [Data] { state.withLock { $0.pictures } }

        func attach(_ data: Data, _ name: String, _ type: String) throws -> AttachmentInfo {
            try state.withLock {
                if $0.failsPicture { throw ProtocolError(code: .internalError, message: "disk full") }
                $0.pictures.append(data)
            }
            return AttachmentInfo(id: AttachmentID(hashing: data), name: name, kind: .image, mimeType: type, size: Int64(data.count))
        }

        func prompt(_ params: AgentPromptParams, _ notes: PromptNotes) async throws {
            await state.withLock { $0.gate }?.wait()
            try state.withLock {
                if $0.failsPrompt { throw ProtocolError(code: .sessionBusy, message: "busy") }
                $0.prompts.append((params, notes))
            }
        }
    }

    struct Rig {
        let browser: Browser
        let outbox = Outbox()
        let service: BrowserNotesService
        let agents: [AgentID]
        var tab: BrowserTabID { browser.tab }

        static func make() async throws -> Rig {
            let browser = try await Browser.make()
            let agents = ["one", "two"].map { AgentID(host: browser.session.id.host, local: $0) }
            try await browser.store.updateSession(browser.session.id) { session in
                session.agents = agents.map { Agent(id: $0, conversationID: $0.local, previousConversationIDs: []) }
            }
            try await browser.service.navigate(BrowserNavigateParams(tabID: browser.tab, url: "https://a.test/"), origin: .person)
            browser.fake.reply(for: "element", ok: true, result: BrowserPageElementTests.good)
            browser.fake.reply(for: "capture", ok: true, result: capture("one"))
            let rig = Rig(browser: browser, agents: agents)
            await rig.service.start()
            return rig
        }

        private init(browser: Browser, agents: [AgentID]) {
            (self.browser, self.agents) = (browser, agents)
            service = Self.service(browser, outbox)
        }

        static func service(_ browser: Browser, _ outbox: Outbox, hubCapacity: Int = EventHub.defaultCapacity) -> BrowserNotesService {
            BrowserNotesService(
                disk: BrowserNotesStore(database: browser.store.database, root: root(browser)), store: browser.store, hub: browser.hub,
                browser: browser.service, attach: { data, name, type, _ in try outbox.attach(data, name, type) },
                prompt: { try await outbox.prompt($0, $1) }, hubCapacity: hubCapacity)
        }

        static func root(_ browser: Browser) -> URL { browser.temp.url.appending(path: "home/browser-notes", directoryHint: .isDirectory) }
        static func capture(_ text: String) -> [String: String] { ["type": "image/png", "data": Data(text.utf8).base64EncodedString()] }

        @discardableResult
        func add(_ text: String) async throws -> PromptNote {
            try await service.add(BrowserNoteAddParams(tabID: tab, query: PageElementQuery(x: 0.5, y: 0.5), text: text))
        }
        func texts() async throws -> [String] { try await service.list(tab).notes.map(\.text) }
        func files() -> [String] {
            (try? FileManager.default.contentsOfDirectory(atPath: Self.root(browser).appending(path: tab.local).path)) ?? []
        }
        func rows() throws -> Int { try #require(browser.store.database).read { try $0.notes(in: .browser).count } }
        func send(_ message: String? = nil, lastViewed: AgentID? = nil) async throws {
            try await service.send(BrowserNoteSendParams(tabID: tab, message: message, lastViewed: lastViewed ?? agents[0]))
        }

        func teardown() async {
            await service.stop()
            await browser.teardown()
        }
    }

    private func withRig(_ body: (Rig) async throws -> Void) async throws {
        let rig = try await Rig.make()
        do { try await body(rig) } catch {
            await rig.teardown()
            throw error
        }
        await rig.teardown()
    }

    private func expect(_ code: ProtocolError.Code, sourceLocation: SourceLocation = #_sourceLocation, _ body: () async throws -> Void) async {
        do {
            try await body()
            Issue.record("expected \(code)", sourceLocation: sourceLocation)
        } catch {
            #expect((error as? ProtocolError)?.code == code, "\(error)", sourceLocation: sourceLocation)
        }
    }

    // MARK: Notes

    @Test func aNoteIsKeptAndPublishedWithItsCount() async throws {
        try await withRig { rig in
            var events = rig.browser.hub.subscribe().makeAsyncIterator()
            let note = try await rig.add("  make it red \n")
            #expect(note.text == "make it red" && note.view?.url == "https://example.com/a" && note.image == nil)
            guard case .element(let element) = note.target else { Issue.record("\(note.target)"); return }
            #expect(element.selector == ["#save"])
            var published: BrowserNotes?
            while published == nil, let event = await events.next() { if case .browserNotes(let notes) = event.event { published = notes } }
            #expect(published == BrowserNotes(sessionID: rig.browser.session.id, tabID: rig.tab, notes: [note]))
            #expect(try await rig.service.list(rig.tab) == published)
            #expect(await rig.browser.tabNow()?.noteCount == 1)
            #expect(rig.files().count == 1)
        }
    }

    @Test func editRemoveAndClear() async throws {
        try await withRig { rig in
            rig.browser.fake.reply(for: "capture", ok: true, result: Rig.capture("other"))
            let third = try await rig.add("c")
            rig.browser.fake.reply(for: "capture", ok: true, result: Rig.capture("one"))
            let (first, second) = (try await rig.add("a"), try await rig.add("b"))
            #expect(rig.files().count == 2)
            try await rig.service.remove(BrowserNoteTarget(tabID: rig.tab, id: third.id))
            #expect(rig.files().count == 1, "two notes on one view share its picture")
            try await rig.service.edit(BrowserNoteEditParams(tabID: rig.tab, id: first.id, text: "a2"))
            #expect(try await rig.texts() == ["a2", "b"])
            try await rig.service.remove(BrowserNoteTarget(tabID: rig.tab, id: second.id))
            #expect(try await rig.texts() == ["a2"])
            #expect(rig.files().count == 1)
            #expect(await rig.browser.tabNow()?.noteCount == 1)
            await expect(.notFound) { try await rig.service.remove(BrowserNoteTarget(tabID: rig.tab, id: second.id)) }
            await expect(.notFound) { try await rig.service.edit(BrowserNoteEditParams(tabID: rig.tab, id: "x", text: "")) }
            try await rig.service.clear(rig.tab)
            let left = try await rig.texts()
            #expect(left.isEmpty)
            #expect(rig.files().isEmpty)
            #expect(try rig.rows() == 0)
            #expect(await rig.browser.tabNow()?.noteCount == nil)
        }
    }

    @Test func limitsAndUnknownTabs() async throws {
        try await withRig { rig in
            await expect(.invalidRequest) { try await rig.add(String(repeating: "a", count: PromptNote.maxTextBytes + 1)) }
            let ghost = BrowserTabID(host: rig.tab.host, local: "ghost")
            await expect(.notFound) { _ = try await rig.service.list(ghost) }
            await expect(.notFound) { try await rig.service.send(BrowserNoteSendParams(tabID: ghost)) }
            for index in 0..<PromptNotes.maxNotes - 1 { try await rig.add("\(index)") }
            // Two at once for the last place: one gets it.
            async let left = try? rig.add("left")
            async let right = try? rig.add("right")
            let added = await [left, right]
            #expect(added.compactMap(\.self).count == 1)
            await expect(.invalidRequest) { try await rig.add("one more") }
            #expect(try await rig.texts().count == PromptNotes.maxNotes)
        }
    }

    @Test func aFailedCaptureAddsNothing() async throws {
        try await withRig { rig in
            rig.browser.fake.reply(for: "capture", ok: true, result: ["type": "text/html", "data": "AQID"])
            await expect(.browserUnavailable) { try await rig.add("a") }
            let left = try await rig.texts()
            #expect(left.isEmpty)
            #expect(rig.files().isEmpty)
            #expect(await rig.browser.tabNow()?.noteCount == nil)
        }
    }

    // MARK: Restart and removal

    @Test func notesSurviveARestart() async throws {
        try await withRig { rig in
            let note = try await rig.add("keep")
            await rig.service.stop()
            // A crash between a note and its count.
            #expect(await rig.browser.store.setBrowserNoteCount(7, of: rig.tab))
            let stray = Rig.root(rig.browser).appending(path: "gone", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: stray, withIntermediateDirectories: true)
            let next = Rig.service(rig.browser, rig.outbox)
            await next.start()
            #expect(try await next.list(rig.tab).notes == [note])
            #expect(await rig.browser.tabNow()?.noteCount == 1)
            #expect(!FileManager.default.fileExists(atPath: stray.path))
            try await next.send(BrowserNoteSendParams(tabID: rig.tab, lastViewed: rig.agents[0]))
            #expect(rig.outbox.pictures == [Data("one".utf8)])
            await next.stop()
        }
    }

    @Test func oneUnreadableNoteCostsNoOther() async throws {
        try await withRig { rig in
            try await rig.add("good")
            await rig.service.stop()
            let database = try #require(rig.browser.store.database)
            let row = try #require(try database.read { try $0.notes(in: .browser).first })
            var json = try #require(JSONSerialization.jsonObject(with: row.json) as? [String: Any])
            json["notes"] = [["note": 5], "x"] + (json["notes"] as? [Any] ?? [])
            let data = try JSONSerialization.data(withJSONObject: json)
            try database.write { tx in
                try tx.upsertNotes(in: .browser, tabID: row.tabID, sessionID: row.sessionID, json: data)
                try tx.upsertNotes(in: .browser, tabID: "junk", sessionID: row.sessionID, json: Data("{".utf8))
            }
            let next = Rig.service(rig.browser, rig.outbox)
            await next.start()
            #expect(try await next.list(rig.tab).notes.map(\.text) == ["good"])
            await next.stop()
        }
    }

    /// A row naming a file outside the tab's folder reads nothing.
    @Test func aPictureIsNamedByItsHashAlone() async throws {
        try await withRig { rig in
            let disk = BrowserNotesStore(database: nil, root: Rig.root(rig.browser))
            let secret = Rig.root(rig.browser).deletingLastPathComponent().appending(path: "secret")
            try Data("s".utf8).write(to: secret)
            #expect(disk.picture(.init(hash: "../../secret", type: "image/png"), of: rig.tab) == nil)
            let hostile = BrowserTabID(host: rig.tab.host, local: "..")
            #expect(throws: ProtocolError.self) { try disk.writePicture(Data("x".utf8), type: "image/png", of: hostile) }
            disk.keepPictures([], of: hostile)
            #expect(FileManager.default.fileExists(atPath: secret.path))
        }
    }

    @Test func notesGoWithTheirTab() async throws {
        try await withRig { rig in
            try await rig.add("a")
            try await rig.browser.store.applyLayout([.closeTab(.browser(rig.tab))], to: rig.browser.session.id)
            #expect(await waitFor { (try? rig.rows()) == 0 && rig.files().isEmpty })
        }
    }

    /// Rows that can't be read are neither written over nor swept.
    @Test func unreadableRowsStopEveryAdd() async throws {
        try await withRig { rig in
            try await rig.add("a")
            await rig.service.stop()
            try #require(rig.browser.store.database).close()
            let next = Rig.service(rig.browser, rig.outbox)
            await next.start()
            await expect(.internalError) {
                _ = try await next.add(BrowserNoteAddParams(tabID: rig.tab, query: PageElementQuery(x: 0, y: 0), text: "b"))
            }
            #expect(rig.files().count == 1)
            #expect(await rig.browser.tabNow()?.noteCount == 1, "still keeps an agent from closing it")
            await next.stop()
        }
    }

    /// A row this build can't decode keeps its pictures and count, and no new note replaces it.
    @Test func anUnreadableRowIsLeftAlone() async throws {
        try await withRig { rig in
            try await rig.add("a")
            await rig.service.stop()
            let database = try #require(rig.browser.store.database)
            let session = rig.browser.session.id.description
            try database.write { try $0.upsertNotes(in: .browser, tabID: rig.tab.description, sessionID: session, json: Data("{".utf8)) }
            let next = Rig.service(rig.browser, rig.outbox)
            await next.start()
            await expect(.internalError) {
                _ = try await next.add(BrowserNoteAddParams(tabID: rig.tab, query: PageElementQuery(x: 0, y: 0), text: "b"))
            }
            #expect(rig.files().count == 1)
            #expect(await rig.browser.tabNow()?.noteCount == 1)
            #expect(try database.read { try $0.notes(in: .browser).map(\.json) } == [Data("{".utf8)])
            await next.stop()
        }
    }

    /// The session's own row didn't load: its notes wait for the build that reads it.
    @Test func notesOfASessionThatDidntLoadStay() async throws {
        try await withRig { rig in
            try await rig.add("a")
            await rig.service.stop()
            let database = try #require(rig.browser.store.database)
            let session = SessionID(host: rig.tab.host, local: "newer")
            let tab = BrowserTabID(host: rig.tab.host, local: "theirs")
            let disk = BrowserNotesStore(database: database, root: Rig.root(rig.browser))
            let picture = try disk.writePicture(Data("p".utf8), type: "image/png", of: tab)
            let entry = BrowserNotesStore.Entry(note: PromptNote(id: "n", text: "x", target: .unknown("x")), picture: picture)
            try database.write {
                try $0.upsertSession(StoredSession(id: session.description, projectID: rig.browser.session.projectID.description, json: Data("{".utf8)))
            }
            try disk.save(.init(session: session, entries: [entry]), of: tab)
            let next = Rig.service(rig.browser, rig.outbox)
            await next.start()
            #expect(disk.picture(picture, of: tab) == Data("p".utf8))
            #expect(try rig.rows() == 2)
            await next.stop()
        }
    }

    /// A note that can't be saved isn't there, and leaves no picture.
    @Test func aFailedSaveAddsNothing() async throws {
        try await withRig { rig in
            try #require(rig.browser.store.database).close()
            await #expect(throws: (any Error).self) { try await rig.add("a") }
            let left = try await rig.texts()
            #expect(left.isEmpty)
            #expect(rig.files().isEmpty)
        }
    }

    /// The agent has them: an error would have the person send them again.
    @Test func aSendThatCantClearItsNotesStillSucceeds() async throws {
        try await withRig { rig in
            try await rig.add("a")
            let gate = Gate()
            rig.outbox.state.withLock { $0.gate = gate }
            let sending = Task { try await rig.send() }
            #expect(await waitFor { rig.outbox.pictures.count == 1 })
            try #require(rig.browser.store.database).close()
            await gate.open()
            try await sending.value
            #expect(rig.outbox.prompts.count == 1)
        }
    }

    /// Cut off by the hub, it follows again and still sees the tab go.
    @Test func aFloodOfEventsDoesntLoseATabsEnd() async throws {
        try await withRig { rig in
            try await rig.add("a")
            await rig.service.stop()
            let next = Rig.service(rig.browser, rig.outbox, hubCapacity: 1)
            await next.start()
            for _ in 0..<200 { rig.browser.hub.publish(.usageUpdated([:])) }
            try await rig.browser.store.applyLayout([.closeTab(.browser(rig.tab))], to: rig.browser.session.id)
            #expect(await waitFor { rig.files().isEmpty })
            await next.stop()
        }
    }

    @Test func aGoneTabHasNoCountOrAgent() async throws {
        try await withRig { rig in
            let ghost = BrowserTabID(host: rig.tab.host, local: "ghost")
            #expect(await !rig.browser.store.setBrowserNoteCount(1, of: ghost))
            await expect(.notFound) { try await rig.browser.store.setBrowserNotesAgent(nil, of: ghost) }
        }
    }

    @Test func notesGoWithTheirProject() async throws {
        try await withRig { rig in
            try await rig.add("a")
            _ = try await rig.browser.store.removeProject(rig.browser.session.projectID)
            #expect(await waitFor { rig.files().isEmpty })
        }
    }

    /// The tab closes while its picture is taken: no note, no file.
    @Test func aTabClosedDuringAnAddKeepsNothing() async throws {
        try await withRig { rig in
            rig.browser.fake.hang("capture")
            let adding = Task { try await rig.add("a") }
            #expect(await rig.browser.until { rig.browser.fake.requests(op: "capture").count == 1 })
            try await rig.browser.store.applyLayout([.closeTab(.browser(rig.tab))], to: rig.browser.session.id)
            rig.browser.answer("capture", ok: false, code: "noTab")
            await #expect(throws: (any Error).self) { try await adding.value }
            #expect(try rig.rows() == 0)
            #expect(rig.files().isEmpty)
        }
    }

    // MARK: Sending

    @Test func aSendIsOnePromptWithOnePicturePerView() async throws {
        try await withRig { rig in
            try await rig.add("a")
            try await rig.add("b")
            rig.browser.fake.reply(for: "capture", ok: true, result: Rig.capture("two"))
            try await rig.add("c")
            try await rig.service.send(BrowserNoteSendParams(tabID: rig.tab, message: " fix ", lastViewed: rig.agents[1], delivery: .now))
            let sent = try #require(rig.outbox.prompts.first)
            #expect(rig.outbox.prompts.count == 1 && rig.outbox.pictures == [Data("one".utf8), Data("two".utf8)])
            #expect(sent.params.agentID == rig.agents[1] && sent.params.delivery == .now)
            #expect(sent.params.attachments?.map(\.number) == [1, 2])
            #expect(sent.notes.message == "fix" && sent.notes.notes.map(\.text) == ["a", "b", "c"] && sent.notes.notes.map(\.image) == [1, 1, 2])
            #expect(sent.params.text.contains("Note 3: c") && sent.params.text.contains("[Image #2]"))
            let left = try await rig.texts()
            #expect(left.isEmpty)
            #expect(rig.files().isEmpty)
            #expect(await rig.browser.tabNow()?.noteCount == nil)
        }
    }

    @Test(arguments: [true, false])
    func aFailedSendKeepsEveryNote(picture: Bool) async throws {
        try await withRig { rig in
            try await rig.add("a")
            try await rig.add("b")
            rig.outbox.state.withLock { if picture { $0.failsPicture = true } else { $0.failsPrompt = true } }
            await #expect(throws: ProtocolError.self) { try await rig.send() }
            #expect(try await rig.texts() == ["a", "b"])
            #expect(rig.files().count == 1)
            rig.outbox.state.withLock { ($0.failsPicture, $0.failsPrompt) = (false, false) }
            try await rig.send()
            #expect(rig.outbox.prompts.first?.notes.notes.map(\.text) == ["a", "b"])
        }
    }

    @Test func whatChangesDuringASendStays() async throws {
        try await withRig { rig in
            try await rig.add("sent")
            let edited = try await rig.add("before")
            let gate = Gate()
            rig.outbox.state.withLock { $0.gate = gate }
            let sending = Task { try await rig.send() }
            #expect(await waitFor { rig.outbox.pictures.count == 1 })
            await expect(.invalidRequest) { try await rig.send() }
            try await rig.add("new")
            try await rig.service.edit(BrowserNoteEditParams(tabID: rig.tab, id: edited.id, text: "after"))
            await gate.open()
            try await sending.value
            #expect(rig.outbox.prompts.map { $0.notes.notes.map(\.text) } == [["sent", "before"]])
            #expect(try await rig.texts() == ["after", "new"])
            #expect(rig.files().count == 1, "the picture is still theirs")
        }
    }

    @Test func aLostPictureCostsOnlyItself() async throws {
        try await withRig { rig in
            try await rig.add("a")
            try FileManager.default.removeItem(at: Rig.root(rig.browser).appending(path: rig.tab.local))
            try await rig.send()
            let sent = try #require(rig.outbox.prompts.first)
            #expect(sent.params.attachments == nil && sent.notes.notes.map(\.image) == [nil] && !sent.params.text.contains("[Image"))
        }
    }

    @Test func nothingToSay() async throws {
        try await withRig { rig in
            await expect(.invalidRequest) { try await rig.send("only a message") }
            try await rig.add("")
            await expect(.invalidRequest) { try await rig.send("  ") }
            await expect(.invalidRequest) { try await rig.send(String(repeating: "a", count: PromptNotes.maxMessageBytes + 1)) }
            try await rig.send("look here")
            #expect(rig.outbox.prompts.count == 1)
        }
    }

    // MARK: Recipient

    @Test func theChosenAgentWinsAndAClosedOneLeavesTheNotes() async throws {
        try await withRig { rig in
            try await rig.add("a")
            let ghost = AgentID(host: rig.tab.host, local: "ghost")
            await expect(.notFound) { try await rig.service.setAgent(BrowserNoteAgentParams(tabID: rig.tab, agentID: ghost)) }
            try await rig.service.setAgent(BrowserNoteAgentParams(tabID: rig.tab, agentID: rig.agents[1]))
            #expect(await rig.browser.tabNow()?.notesAgent == rig.agents[1])
            try await rig.send(lastViewed: rig.agents[0])
            #expect(rig.outbox.prompts.last?.params.agentID == rig.agents[1])
            try await rig.add("b")
            // Only the picked one closes: the notes don't go to another the person didn't choose.
            try await rig.browser.store.updateSession(rig.browser.session.id) { $0.agents.removeLast() }
            await expect(.notFound) { try await rig.send(lastViewed: rig.agents[0]) }
            #expect(try await rig.texts() == ["b"])
            try await rig.service.setAgent(BrowserNoteAgentParams(tabID: rig.tab, agentID: nil))
            #expect(await rig.browser.tabNow()?.notesAgent == nil)
        }
    }
}
