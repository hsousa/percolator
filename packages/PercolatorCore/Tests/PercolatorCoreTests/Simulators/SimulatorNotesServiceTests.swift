import Foundation
import PercolatorProtocol
import PercolatorStore
import Synchronization
import Testing
@testable import PercolatorCore

/// Notes on an app in a simulator tab (#1648): what the daemon reads and captures for one. What it shares with page notes
/// (limits, restarts, sends) is `BrowserNotesServiceTests`'.
@Suite(.timeLimit(.minutes(1))) struct SimulatorNotesServiceTests {
    static let host = HostID(rawValue: "h")
    static let udid = "6F1D2B3A-0000-4000-8000-000000000002"
    static let elements = #"""
        [{"enabled":true,"h":0.5,"label":"Row","role":"Group","w":1,"x":0,"y":0},
         {"enabled":true,"h":0.1,"identifier":"save","label":"Save","role":"Button","value":"typed secret","w":0.5,"x":0.1,"y":0.2}]
        """#

    static func tree(_ elements: String = elements, app: String = "Shop", height: String = "800") -> [String: String] {
        ["width": "400", "height": height, "app": app, "elements": elements]
    }
    static func moved(to y: String) -> String { elements.replacingOccurrences(of: #""y":0.2"#, with: "\"y\":\(y)") }

    /// Lists one device; each capture is a picture of its number, after `onCapture` (the app doing something meanwhile).
    final class Simctl: SimctlRunning, Sendable {
        let captures = Mutex(0)
        let onCapture = Mutex<(@Sendable (Int) async throws -> Void)?>(nil)
        /// Every capture shows the same.
        let isStill = Mutex(false)

        func run(_ arguments: [String]) async throws -> Data {
            if arguments.first == "list" {
                return Data(SimulatorProviderTests.listJSON.replacingOccurrences(of: "\"A1\"", with: "\"\(udid)\"").utf8)
            }
            guard arguments.first == "io", let target = arguments.last else { return Data() }
            let number = captures.withLock { $0 += 1; return $0 }
            try await onCapture.withLock { $0 }?(number)
            let shown = isStill.withLock { $0 } ? 1 : number
            try SimulatorScreenshotTurnTests.marked(2 + shown, 40).write(to: URL(filePath: target))
            return Data()
        }
    }

    struct Rig {
        let temp: TempDir
        let hub: EventHub
        let store: StateStore
        let worker: StubWorker
        let simctl = Simctl()
        let outbox = BrowserNotesServiceTests.Outbox()
        let service: SimulatorNotesService
        let session: Session
        let tab: SimulatorTabID
        let holder = UUID()

        static func make() async throws -> Rig {
            let temp = try TempDir()
            let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
            try paths.createDirectories()
            let hub = EventHub()
            let store = StateStore(paths: paths, hub: hub)
            let project = Project(id: ProjectID(host: host, local: "p"), name: "p", path: temp.url.path, isGitRepository: false)
            _ = try await store.addProject(at: project.path) { project }
            let session = Session(
                id: SessionID(host: host, local: "s"), projectID: project.id, name: "s", workspace: .root, status: .idle,
                agents: [Agent(id: AgentID(host: host, local: "a"), conversationID: "a", previousConversationIDs: [])],
                createdAt: Date(timeIntervalSince1970: 1), lastActivityAt: Date(timeIntervalSince1970: 1))
            try await store.insert(session)
            let tab = try await store.openSimulatorTab(
                udid: udid, region: .side, in: session.id, newID: SimulatorTabID(host: host, local: "m"), openedBy: session.agents[0].id)
            let worker = StubWorker(capabilities: ["accessibility"])
            await worker.setReply("uiTree", result: tree())
            let rig = Rig(temp: temp, hub: hub, store: store, worker: worker, session: session, tab: tab, paths: paths)
            _ = try await rig.simulators.attach(SimulatorDeviceParams(sessionID: session.id, udid: udid), holder: rig.holder, wantsRing: false)
            await rig.service.start()
            return rig
        }

        let simulators: SimulatorService

        private init(temp: TempDir, hub: EventHub, store: StateStore, worker: StubWorker, session: Session, tab: SimulatorTabID, paths: PercolatorPaths) {
            (self.temp, self.hub, self.store, self.worker, self.session, self.tab) = (temp, hub, store, worker, session, tab)
            simulators = SimulatorService(
                simctl: simctl, workerFactory: { _ in worker }, attachments: RecordingAttacher(), validator: SimulatorProvider.validateLoose)
            service = SimulatorNotesService(
                disk: SimulatorNotesStore(database: store.database, root: paths.simulatorNotesRoot), store: store, hub: hub, simulators: simulators,
                attach: { [outbox] data, name, type, _ in try outbox.attach(data, name, type) }, prompt: { [outbox] in try await outbox.prompt($0, $1) })
        }

        @discardableResult
        func add(
            _ text: String = "n", x: Double = 0.2, y: Double = 0.25, control: AppControl? = nil, udid: String = udid, session other: SessionID? = nil,
            connection: UUID? = nil
        ) async throws -> PromptNote {
            try await service.add(
                SimulatorNoteAddParams(sessionID: other ?? session.id, tabID: tab, udid: udid, x: x, y: y, control: control, text: text),
                connection: connection ?? holder)
        }
        func notes() async throws -> [PromptNote] { try await service.list(SimulatorNotesTarget(sessionID: session.id, tabID: tab)).notes }
        func tabNow() async -> SimulatorTab? { await store.session(session.id)?.simulatorTabs?.first }
        func onCapture(_ body: @escaping @Sendable (Int) async throws -> Void) { simctl.onCapture.withLock { $0 = body } }
    }

    private func withRig(_ body: (Rig) async throws -> Void) async throws {
        let rig = try await Rig.make()
        let result = await Result { try await body(rig) }
        await rig.service.stop()
        await rig.simulators.shutdownAll()
        rig.temp.remove()
        try result.get()
    }

    private func expect(_ code: ProtocolError.Code, sourceLocation: SourceLocation = #_sourceLocation, _ body: () async throws -> Void) async {
        do {
            try await body()
            Issue.record("expected \(code)", sourceLocation: sourceLocation)
        } catch {
            #expect((error as? ProtocolError)?.code == code, "\(error)", sourceLocation: sourceLocation)
        }
    }

    @Test func aNoteNamesItsControlButNeverWhatWasTyped() async throws {
        try await withRig { rig in
            var events = rig.hub.subscribe().makeAsyncIterator()
            let note = try await rig.add("bigger")
            #expect(note.target == .control(AppControl(app: "Shop", role: "Button", label: "Save", identifier: "save", x: 0.1, y: 0.2, width: 0.5, height: 0.1)))
            #expect(note.screen == DeviceScreen(udid: Self.udid, name: "iPhone 18 Pro", width: 400, height: 800))
            #expect(!String(decoding: try PercolatorJSON.encoder().encode(note), as: UTF8.self).contains("secret"))
            var published: SimulatorNotes?
            while published == nil, let event = await events.next() { if case .simulatorNotes(let notes) = event.event { published = notes } }
            #expect(published == SimulatorNotes(sessionID: rig.session.id, tabID: rig.tab, notes: [note]))
            #expect(await rig.tabNow()?.noteCount == 1)
        }
    }

    @Test func aPickedControlWinsOverThePoint() async throws {
        try await withRig { rig in
            // Its words come from the screen, not from the client.
            let picked = AppControl(app: "Shop", role: "Button", label: "Forged", identifier: "save", x: 0, y: 0, width: 0, height: 0)
            guard case .control(let found) = try await rig.add(x: 0.9, y: 0.4, control: picked).target else { Issue.record("no control"); return }
            #expect(found.label == "Save")
            await expect(.notFound) { try await rig.add(control: AppControl(role: "Button", label: "Gone", x: 0, y: 0, width: 1, height: 1)) }
            #expect(rig.simctl.captures.withLock { $0 } == 1)
        }
    }

    @Test func nothingThereMakesASpotOfThisScreen() async throws {
        try await withRig { rig in
            let note = try await rig.add(x: 0.5, y: 0.9)
            #expect(note.target == .control(.spot(x: 0.5, y: 0.9, app: "Shop")))
            #expect(note.screen?.mark == (try SimulatorService.uiTree(from: Self.tree())).mark)
        }
    }

    /// Its name can't say which one it is: the note keeps the screen, as a spot's does.
    @Test func oneOfSeveralAlikeKeepsTheScreen() async throws {
        try await withRig { rig in
            let twins = Self.elements.replacingOccurrences(of: "Row\",\"role\":\"Group", with: "Save\",\"identifier\":\"save\",\"role\":\"Button")
            await rig.worker.setReply("uiTree", result: Self.tree(twins))
            let note = try await rig.add()
            #expect(note.screen?.mark == (try SimulatorService.uiTree(from: Self.tree(twins))).mark)
        }
    }

    /// A timer ticks while its picture is taken.
    @Test func aControlWhoseLabelChangesMeanwhileIsNoted() async throws {
        try await withRig { rig in
            let timer = Self.elements.replacingOccurrences(of: #""identifier":"save","#, with: "")
            await rig.worker.setReply("uiTree", result: Self.tree(timer))
            rig.onCapture { _ in
                await rig.worker.setReply("uiTree", result: Self.tree(timer.replacingOccurrences(of: "Save", with: "Saved")))
            }
            guard case .control(let control) = try await rig.add().target else { Issue.record("no control"); return }
            #expect(control.label == "Save" && rig.simctl.captures.withLock { $0 } == 1)
        }
    }

    /// The picture shows the control where the note says it is.
    @Test func aScreenThatMovesIsCapturedAgain() async throws {
        try await withRig { rig in
            rig.onCapture { number in
                if number == 1 { await rig.worker.setReply("uiTree", result: Self.tree(Self.moved(to: "0.3"))) }
            }
            guard case .control(let control) = try await rig.add().target else { Issue.record("no control"); return }
            #expect(control.y == 0.3 && rig.simctl.captures.withLock { $0 } == 2)
        }
    }

    @Test func aScreenThatNeverRestsIsTakenAfterThreeTries() async throws {
        try await withRig { rig in
            rig.onCapture { await rig.worker.setReply("uiTree", result: Self.tree(Self.moved(to: "0.\(3 + $0)"))) }
            try await rig.add()
            #expect(rig.simctl.captures.withLock { $0 } == SimulatorNotedTabs.maxCaptureAttempts)
        }
    }

    @Test(arguments: [tree("[]"), tree(app: "Mail")])
    func aControlThatGoesMeanwhileAddsNothing(after: [String: String]) async throws {
        try await withRig { rig in
            rig.onCapture { _ in await rig.worker.setReply("uiTree", result: after) }
            await expect(.invalidRequest) { try await rig.add() }
            let left = try await rig.notes()
            #expect(left.isEmpty)
            #expect(await rig.tabNow()?.noteCount == nil)
        }
    }

    @Test func whatCantBeNoted() async throws {
        try await withRig { rig in
            await expect(.invalidRequest) { try await rig.add(x: 1.2) }
            await expect(.invalidRequest) { try await rig.add(x: .nan) }
            await expect(.invalidRequest) { try await rig.add(udid: "6F1D2B3A-0000-4000-8000-000000000003") }
            // The device is held by another connection.
            await expect(.simulatorNotAttached) { try await rig.add(connection: UUID()) }
            #expect(rig.simctl.captures.withLock { $0 } == 0)
        }
    }

    /// The session a request names is the one a remote connection's topic was checked for.
    @Test func aTabOfAnotherSessionIsNotFound() async throws {
        try await withRig { rig in
            try await rig.add()
            let other = SessionID(host: Self.host, local: "other")
            let target = SimulatorNotesTarget(sessionID: other, tabID: rig.tab), id = try await rig.notes()[0].id
            await expect(.notFound) { _ = try await rig.service.list(target) }
            await expect(.notFound) { try await rig.add(session: other) }
            await expect(.notFound) { try await rig.service.edit(SimulatorNoteEditParams(sessionID: other, tabID: rig.tab, id: id, text: "x")) }
            await expect(.notFound) { try await rig.service.remove(SimulatorNoteTarget(sessionID: other, tabID: rig.tab, id: id)) }
            await expect(.notFound) { try await rig.service.clear(target) }
            await expect(.notFound) { try await rig.service.setAgent(SimulatorNoteAgentParams(sessionID: other, tabID: rig.tab, agentID: nil)) }
            await expect(.notFound) { try await rig.service.send(SimulatorNoteSendParams(sessionID: other, tabID: rig.tab)) }
            #expect(try await rig.notes().map(\.text) == ["n"])
        }
    }

    @Test func aSendIsOnePromptWithOnePicturePerScreen() async throws {
        try await withRig { rig in
            rig.simctl.isStill.withLock { $0 = true }
            try await rig.add("one")
            let second = try await rig.add("two", x: 0.9, y: 0.45)
            rig.simctl.isStill.withLock { $0 = false }
            try await rig.add("three", x: 0.5, y: 0.9)
            try await rig.service.edit(SimulatorNoteEditParams(sessionID: rig.session.id, tabID: rig.tab, id: second.id, text: "zwei"))
            try await rig.service.send(SimulatorNoteSendParams(sessionID: rig.session.id, tabID: rig.tab, message: "please", delivery: .now))
            let sent = try #require(rig.outbox.prompts.first)
            #expect(sent.params.agentID == rig.session.agents[0].id && sent.params.delivery == .now)
            #expect(sent.notes.notes.map(\.text) == ["one", "zwei", "three"] && sent.notes.notes.map(\.image) == [1, 1, 2])
            #expect(sent.params.text.contains("BEGIN APP TEXT") && !sent.params.text.contains("secret"))
            let left = try await rig.notes()
            #expect(left.isEmpty)
            #expect(await rig.tabNow()?.noteCount == nil)
        }
    }

    /// Notes stay when the tab shows another device, and go with the tab.
    @Test func notesOutliveADeviceSwitchButNotTheirTab() async throws {
        try await withRig { rig in
            try await rig.add()
            let next = SimulatorTabDeviceParams(sessionID: rig.session.id, tabID: rig.tab, udid: "6F1D2B3A-0000-4000-8000-000000000003")
            _ = try await rig.store.setSimulatorTabDevice(next)
            #expect(try await rig.notes().first?.screen?.udid == Self.udid)
            let database = try #require(rig.store.database)
            _ = try await rig.store.applyLayout([.closeTab(.simulator(rig.tab))], to: rig.session.id)
            #expect(await waitFor { (try? database.read { try $0.notes(in: .simulator).isEmpty }) == true })
        }
    }

    /// `simulator.notes.*` from the request to the agent's message, with the real attachment store and prompt path.
    @Test func everyRequestReachesTheNotesAndASendReachesTheAgent() async throws {
        let base = try await BrowserRequestRoutingTests.Rig.make()
        let f = base.f, manager = f.manager, session = base.session, agent = try #require(session.agents.first?.id)
        let attachments = AttachmentService(store: f.attachmentStore, locate: { [store = f.store] agent in
            (await store.session(containingAgent: agent)).map { ($0.projectID, $0.id) }
        })
        let worker = StubWorker(capabilities: ["accessibility"]), holder = UUID()
        await worker.setReply("uiTree", result: Self.tree())
        let simulators = SimulatorService(
            simctl: Simctl(), workerFactory: { _ in worker }, attachments: RecordingAttacher(), validator: SimulatorProvider.validateLoose)
        let notes = SimulatorNotesService(
            disk: SimulatorNotesStore(database: f.database, root: f.paths.simulatorNotesRoot), store: f.store, hub: f.hub, simulators: simulators,
            attach: { try await attachments.ingest(data: $0, name: $1, mimeType: $2, agent: $3) },
            prompt: { try await manager.prompt($0, origin: nil, next: nil, notes: $1) })
        await notes.start()
        let handler = RequestHandler(
            manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test, simulatorNotes: notes)
        let result = await Result {
            let tab = try await f.store.openSimulatorTab(
                udid: Self.udid, region: .side, in: session.id, newID: SimulatorTabID(host: ManagerFixture.host, local: "m"))
            _ = try await simulators.attach(SimulatorDeviceParams(sessionID: session.id, udid: Self.udid), holder: holder, wantsRing: false)
            func ask(_ request: Request) async -> Response { await handler.handle(request, connection: holder) }
            let target = SimulatorNotesTarget(sessionID: session.id, tabID: tab)
            var ids: [String] = []
            for text in ["one", "two", "three"] {
                let answer = await ask(.simulatorNotesAdd(SimulatorNoteAddParams(sessionID: session.id, tabID: tab, udid: Self.udid, x: 0.2, y: 0.25, control: nil, text: text)))
                guard case .simulatorNote(let note) = answer else { Issue.record("\(answer)"); return }
                ids.append(note.id)
            }
            #expect(await ask(.simulatorNotesEdit(SimulatorNoteEditParams(sessionID: session.id, tabID: tab, id: ids[0], text: "uno"))) == .accepted)
            #expect(await ask(.simulatorNotesRemove(SimulatorNoteTarget(sessionID: session.id, tabID: tab, id: ids[2]))) == .accepted)
            #expect(await ask(.simulatorNotesSetAgent(SimulatorNoteAgentParams(sessionID: session.id, tabID: tab, agentID: agent))) == .accepted)
            #expect(await f.store.session(session.id)?.simulatorTabs?.first?.notesAgent == agent)
            guard case .simulatorNotes(let listed) = await ask(.simulatorNotesList(target)) else { Issue.record("no list"); return }
            #expect(listed.notes.map(\.text) == ["uno", "two"])

            try f.fake.enqueue(["#await", FakeLine.initialize(), FakeLine.result("ok")])
            #expect(await ask(.simulatorNotesSend(SimulatorNoteSendParams(sessionID: session.id, tabID: tab, message: "please"))) == .accepted)
            #expect(await waitFor { await !f.agents.conversation(of: agent).items.isEmpty })
            guard case .user(let message)? = await f.agents.conversation(of: agent).items.first else { Issue.record("no message"); return }
            #expect(message.notes?.notes.map(\.text) == ["uno", "two"] && message.attachments?.isEmpty == false)

            _ = await ask(.simulatorNotesAdd(SimulatorNoteAddParams(sessionID: session.id, tabID: tab, udid: Self.udid, x: 0.2, y: 0.25, control: nil, text: "last")))
            #expect(await ask(.simulatorNotesClear(target)) == .accepted)
            #expect(await ask(.simulatorNotesList(target)) == .simulatorNotes(SimulatorNotes(sessionID: session.id, tabID: tab, notes: [])))
        }
        await f.agents.stop(session.agents.map(\.id))
        await notes.stop()
        await simulators.shutdownAll()
        await base.teardown()
        try result.get()
    }

    @Test func anArchivedSessionTakesNone() async throws {
        try await withRig { rig in
            try await rig.store.updateSession(rig.session.id) { $0.status = .archived }
            await expect(.invalidRequest) { try await rig.add() }
        }
    }
}

extension Result where Failure == any Error, Success: ~Copyable {
    fileprivate init(_ body: () async throws -> Success) async {
        do { self = .success(try await body()) } catch { self = .failure(error) }
    }
}
