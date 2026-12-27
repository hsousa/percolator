import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `browser.notes.*` (#1644) from the request to the agent's message, with the real attachment store and prompt path.
@Suite(.timeLimit(.minutes(1))) struct BrowserNotesRoutingTests {
    typealias Rig = BrowserRequestRoutingTests.Rig

    private func withRig(_ body: (Rig, RequestHandler) async throws -> Void) async throws {
        let rig = try await Rig.make()
        let f = rig.f
        let attachments = AttachmentService(store: f.attachmentStore, locate: { [store = f.store] agent in
            (await store.session(containingAgent: agent)).map { ($0.projectID, $0.id) }
        })
        let manager = f.manager
        let notes = BrowserNotesService(
            disk: BrowserNotesStore(database: f.database, root: f.paths.browserNotesRoot), store: f.store, hub: f.hub, browser: rig.service,
            attach: { try await attachments.ingest(data: $0, name: $1, mimeType: $2, agent: $3) },
            prompt: { try await manager.prompt($0, origin: nil, next: nil, notes: $1) })
        await notes.start()
        let handler = RequestHandler(
            manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test,
            browser: rig.service, browserNotes: notes)
        func end() async {
            await f.agents.stop(rig.session.agents.map(\.id))
            await notes.stop()
            await rig.teardown()
        }
        do { try await body(rig, handler) } catch {
            await end()
            throw error
        }
        await end()
    }

    @Test func everyRequestReachesTheNotesAndASendReachesTheAgent() async throws {
        try await withRig { rig, handler in
            let agent = try #require(rig.session.agents.first?.id)
            let query = PageElementQuery(x: 0.5, y: 0.5)
            #expect(await handler.handle(.browserReload(rig.target)) == .accepted)
            rig.fake.reply(for: "element", ok: true, result: BrowserPageElementTests.good)
            rig.fake.reply(for: "capture", ok: true, result: ["type": "image/png", "data": try SimulatorServiceTests.noisyPNG(side: 32).base64EncodedString()])
            guard case .browserNoteFound(let found) = await handler.handle(.browserNotesLookup(BrowserNoteLookupParams(tabID: rig.tab, query: query))) else {
                Issue.record("no lookup"); return
            }
            #expect(found.element?.tag == "button")
            var ids: [String] = []
            for text in ["one", "two", "three"] {
                let answer = await handler.handle(.browserNotesAdd(BrowserNoteAddParams(tabID: rig.tab, query: query, text: text)))
                guard case .browserNote(let note) = answer else { Issue.record("\(answer)"); return }
                ids.append(note.id)
            }
            #expect(await handler.handle(.browserNotesEdit(BrowserNoteEditParams(tabID: rig.tab, id: ids[0], text: "uno"))) == .accepted)
            #expect(await handler.handle(.browserNotesRemove(BrowserNoteTarget(tabID: rig.tab, id: ids[2]))) == .accepted)
            #expect(await handler.handle(.browserNotesSetAgent(BrowserNoteAgentParams(tabID: rig.tab, agentID: agent))) == .accepted)
            guard case .browserNotes(let listed) = await handler.handle(.browserNotesList(rig.target)) else { Issue.record("no list"); return }
            #expect(listed.notes.map(\.text) == ["uno", "two"])

            try rig.f.fake.enqueue(["#await", FakeLine.initialize(), FakeLine.result("ok")])
            #expect(await handler.handle(.browserNotesSend(BrowserNoteSendParams(tabID: rig.tab, message: "please"))) == .accepted)
            let agents = rig.f.agents
            #expect(await waitFor { await !agents.conversation(of: agent).items.isEmpty })
            guard case .user(let message)? = await agents.conversation(of: agent).items.first else { Issue.record("no message"); return }
            #expect(message.notes?.notes.map(\.text) == ["uno", "two"] && message.notes?.notes.map(\.image) == [1, 1])
            #expect(message.attachments?.count == 1, "one picture for one view")
            #expect(await rig.f.store.session(containingBrowserTab: rig.tab)?.browserTabs?.first?.noteCount == nil)

            _ = await handler.handle(.browserNotesAdd(BrowserNoteAddParams(tabID: rig.tab, query: query, text: "last")))
            #expect(await handler.handle(.browserNotesClear(rig.target)) == .accepted)
            #expect(await handler.handle(.browserNotesList(rig.target)) == .browserNotes(BrowserNotes(sessionID: rig.session.id, tabID: rig.tab, notes: [])))
        }
    }

    @Test func withoutABrowserTheyAreUnavailable() async throws {
        let rig = try await ToolScopeRoutingTests.rig()
        defer { rig.f.temp.remove() }
        for request in ToolScopeRoutingTests.browserNotesSamples(BrowserTabID(host: ManagerFixture.host, local: "b")) {
            #expect(await rig.handler.handle(request) == .failure(BrowserService.unavailable), "\(request.method)")
        }
    }
}
