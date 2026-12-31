import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Percolator's section in issue pages (#1707): told to the host when it changes, a person's click told to their connection.
@Suite(.timeLimit(.minutes(1))) struct BrowserServiceIssueSectionTests {
    typealias Rig = BrowserServiceTests.Rig
    static let page = "https://github.com/acme/widgets/issues/42"
    static let issue = WorkItemRecognizer.item(for: page)!
    static let start = #"{"issue":"acme/widgets#42"}"#
    static let show = #"{"issue":"acme/widgets#42","session":{"name":"work","status":"Idle"}}"#
    static let up = ["type": "mouse", "phase": "up", "button": "left", "x": "1", "y": "1", "clicks": "1"]

    /// `loaded`: the tab has a host tab.
    private func withRig(url: String = page, loaded: Bool = true, _ body: (Rig) async throws -> Void) async throws {
        let rig = try await Rig.make(url: url)
        do {
            if loaded { try await rig.service.reload(rig.target, origin: .person) }
            try await body(rig)
        } catch {
            await rig.teardown()
            throw error
        }
        await rig.teardown()
    }

    /// `url state` of every `section` op so far.
    private func sent(_ rig: Rig) -> [String] {
        rig.fake.requests(op: BrowserHostOp.section).map { "\($0.args["url"] ?? "nil") \($0.args["state"] ?? "nil")" }
    }

    private func isTold(_ rig: Rig, _ last: String) async -> Bool {
        await rig.until { if sent(rig).last == last { await rig.service.sectionsAreIdle } else { false } }
    }

    @discardableResult
    private func addWork(_ rig: Rig, status: SessionStatus = .idle) async throws -> SessionID {
        var session = rig.session
        session.id = SessionID(host: rig.session.id.host, local: "work")
        session.name = "work"
        session.status = status
        session.workItem = Self.issue
        try await rig.store.insert(session)
        return session.id
    }

    private func click(_ rig: Rig, by: String, action: String, issue: String = "acme/widgets#42") {
        rig.emit(BrowserHostEventName.sectionClick, ["by": by, "action": action, "issue": issue])
    }

    /// The name the host was given for the last input.
    private func lastName(_ rig: Rig, _ op: String = BrowserHostOp.input) -> String? { rig.fake.requests(op: op).last?.args["by"] }

    // MARK: What the host is told

    @Test func anIssuePageIsToldAndFollowsItsSessions() async throws {
        try await withRig { rig in
            #expect(await isTold(rig, "\(Self.page) \(Self.start)"))
            let work = try await addWork(rig)
            #expect(await isTold(rig, "\(Self.page) \(Self.show)"))
            _ = try await rig.store.updateSession(work) { $0.status = .running }
            #expect(await isTold(rig, "\(Self.page) \(Self.show.replacing("Idle", with: "Working"))"))
            _ = try await rig.store.updateSession(work) { $0.status = .archived }
            #expect(await isTold(rig, "\(Self.page) \(Self.start)"))
            #expect(sent(rig).count == 4, "once per change")
        }
    }

    /// A `.creating` session whose checkout failed.
    @Test func aRemovedSessionLeavesThePage() async throws {
        try await withRig { rig in
            #expect(await isTold(rig, "\(Self.page) \(Self.start)"))
            let work = try await addWork(rig)
            #expect(await isTold(rig, "\(Self.page) \(Self.show)"))
            try await rig.store.removeSession(work)
            #expect(await isTold(rig, "\(Self.page) \(Self.start)"))
        }
    }

    @Test func anotherPageHearsNothingAndLeavingAnIssueClearsIt() async throws {
        try await withRig(url: "https://a.test/") { rig in
            try await addWork(rig)
            rig.emit(BrowserHostEventName.ctx, ["id": "5"])
            #expect(await rig.eventually { $0?.contextID == 5 })
            #expect(sent(rig).isEmpty, "a page that is no issue")
            for url in ["https://gitlab.com/acme/widgets/-/issues/42", "https://github.com/acme/widgets/pull/42"] {
                rig.emit(BrowserHostEventName.url, ["url": url])
                #expect(await rig.eventually { $0?.url == url })
            }
            rig.emit(BrowserHostEventName.url, ["url": Self.page])
            #expect(await isTold(rig, "\(Self.page) \(Self.show)"))
            #expect(sent(rig).count == 1, "no script for another tracker, none for a pull request")
            rig.emit(BrowserHostEventName.url, ["url": "https://a.test/"])
            #expect(await isTold(rig, " "))
            #expect(sent(rig).count == 2)
        }
    }

    @Test func theSettingTurnsItOffAndOnInOpenPages() async throws {
        try await withRig { rig in
            #expect(await isTold(rig, "\(Self.page) \(Self.start)"))
            func settings(_ on: Bool?) -> HostSettings { HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true, browserIssueSection: on) }
            await rig.store.setHostSettings(settings(false))
            #expect(await isTold(rig, " "))
            await rig.store.setHostSettings(settings(true))
            #expect(await isTold(rig, "\(Self.page) \(Self.start)"))
        }
    }

    @Test func aRefusedOneIsToldAgainOnceThePageIsThere() async throws {
        try await withRig(loaded: false) { rig in
            rig.fake.reply(for: BrowserHostOp.section, ok: false, code: "invalidRequest", message: "tab has no page yet")
            try await rig.service.reload(rig.target, origin: .person)
            #expect(await rig.until { if !sent(rig).isEmpty { await rig.service.sectionsAreIdle } else { false } })
            try await rig.service.input(BrowserInputParams(tabID: rig.tab, args: Self.up), connection: UUID())
            #expect(lastName(rig) == nil, "the host took none")
            rig.fake.reply(for: BrowserHostOp.section, ok: true)
            let refused = sent(rig).count
            rig.emit(BrowserHostEventName.ctx, ["id": "5"])
            #expect(await rig.until { sent(rig).count == refused + 1 })
        }
    }

    /// Still running from before an update: it refuses an input with a name, so it gets none and isn't asked again.
    @Test func anOlderHostIsAskedOnceAndItsInputsAreNotNamed() async throws {
        try await withRig(loaded: false) { rig in
            rig.fake.reply(for: BrowserHostOp.section, ok: false, code: "unknownOp")
            try await rig.service.reload(rig.target, origin: .person)
            #expect(await rig.until { if sent(rig).count == 1 { await rig.service.sectionsAreIdle } else { false } })
            try await addWork(rig)
            rig.emit(BrowserHostEventName.ctx, ["id": "5"])
            #expect(await rig.eventually { $0?.contextID == 5 })
            #expect(sent(rig).count == 1)
            try await rig.service.input(BrowserInputParams(tabID: rig.tab, args: Self.up), connection: UUID())
            #expect(rig.fake.requests(op: BrowserHostOp.input).count == 1)
            #expect(lastName(rig) == nil)
        }
    }

    @Test func aNewHostIsToldAgain() async throws {
        try await withRig { rig in
            #expect(await isTold(rig, "\(Self.page) \(Self.start)"))
            rig.fake.crash()
            #expect(await rig.until { await rig.client.status == .restarting })
            try await rig.service.reload(rig.target, origin: .person)
            // As the host does: a page is announced after its `tab.create` was answered. `ready` alone may come before the tab is back.
            rig.emit(BrowserHostEventName.ctx, ["id": "5"])
            #expect(await rig.until { rig.fake.received.contains { $0.launch == 2 && $0.request.op == BrowserHostOp.section } })
        }
    }

    // MARK: Clicks

    @Test func aClickGoesToThePersonWhoseInputItWas() async throws {
        try await withRig { rig in
            #expect(await isTold(rig, "\(Self.page) \(Self.start)"))
            let (local, phone) = (UUID(), UUID())
            let events = rig.hub.subscribeShared()
            try await rig.service.input(BrowserInputParams(tabID: rig.tab, args: Self.up), connection: local)
            let localName = try #require(lastName(rig))
            _ = try await rig.service.remoteInput(
                rig.tab, .mouse(.init(type: .up, button: .left, x: 0.5, y: 0.5, clicks: 1, modifiers: 0)), connection: phone)
            let phoneName = try #require(lastName(rig, BrowserHostOp.remoteInput))
            #expect(localName != phoneName && [localName, phoneName].allSatisfy { $0.wholeMatch(of: #/[0-9]{1,20}/#) != nil })

            let action = BrowserSectionAction(sessionID: rig.session.id, tabID: rig.tab, item: Self.issue)
            click(rig, by: phoneName, action: "start")
            for await event in events {
                guard case .browserSectionAction(let got) = event.sequenced.event else { continue }
                #expect(got == action && event.only == phone)
                break
            }
            try await addWork(rig)
            #expect(await isTold(rig, "\(Self.page) \(Self.show)"))
            let later = rig.hub.subscribeShared()
            click(rig, by: localName, action: "show")
            for await event in later {
                guard case .browserSectionAction(let got) = event.sequenced.event else { continue }
                #expect(got == action && event.only == local)
                break
            }
        }
    }

    @Test func onlyAVerifiedPersonsInputIsNamed() async throws {
        try await withRig { rig in
            #expect(await isTold(rig, "\(Self.page) \(Self.start)"))
            let connection = UUID()
            try await rig.service.input(BrowserInputParams(tabID: rig.tab, args: Self.up), origin: .agent, connection: connection)
            #expect(lastName(rig) == nil, "an unverified local caller")
            _ = try await rig.service.remoteInput(rig.tab, .text("a"), origin: .agent, connection: connection)
            #expect(lastName(rig, BrowserHostOp.remoteInput) == nil)
            try await rig.service.input(BrowserInputParams(tabID: rig.tab, args: Self.up))
            #expect(lastName(rig) == nil, "nobody's connection")
        }
    }

    /// Each differs in one thing from the click that ends the test, the only one told.
    @Test func aClickThatDoesNotFitWhatIsShownDoesNothing() async throws {
        try await withRig { rig in
            #expect(await isTold(rig, "\(Self.page) \(Self.start)"))
            let (gone, person) = (UUID(), UUID())
            try await rig.service.input(BrowserInputParams(tabID: rig.tab, args: Self.up), connection: gone)
            let goneName = try #require(lastName(rig))
            try await rig.service.input(BrowserInputParams(tabID: rig.tab, args: Self.up), connection: person)
            let name = try #require(lastName(rig))
            await rig.service.connectionEnded(gone)
            let events = rig.hub.subscribeShared()
            click(rig, by: goneName, action: "start")
            click(rig, by: "999", action: "start")
            click(rig, by: name, action: "start", issue: "acme/widgets#43")
            click(rig, by: name, action: "show")
            click(rig, by: name, action: "else")
            rig.emit(BrowserHostEventName.sectionClick, [:])
            rig.emit(BrowserHostEventName.sectionClick, ["by": name, "issue": "acme/widgets#42"])
            click(rig, by: name, action: "start")
            // Published after the clicks were folded.
            rig.emit(BrowserHostEventName.ctx, ["id": "77"])
            var told: [UUID?] = []
            loop: for await event in events {
                switch event.sequenced.event {
                case .browserSectionAction: told.append(event.only)
                case .browserTabState(let state) where state.tab.contextID == 77: break loop
                case .sessionUpserted(let session) where session.browserTabs?.contains { $0.contextID == 77 } == true: break loop
                default: break
                }
            }
            #expect(told == [person])
        }
    }

    /// The tab's own session has no button, so a click there was never offered; nor is one while the setting is off.
    @Test func noClickInTheIssuesOwnSessionOrWhenOff() async throws {
        try await withRig { rig in
            _ = try await rig.store.updateSession(rig.session.id) { $0.workItem = Self.issue }
            #expect(await rig.until { if sent(rig).last?.contains(#""own":true"#) == true { await rig.service.sectionsAreIdle } else { false } })
            try await rig.service.input(BrowserInputParams(tabID: rig.tab, args: Self.up), connection: UUID())
            let name = try #require(lastName(rig))
            let events = rig.hub.subscribe()
            click(rig, by: name, action: "show")
            click(rig, by: name, action: "start")
            // After both were folded.
            rig.emit(BrowserHostEventName.ctx, ["id": "76"])
            #expect(await rig.eventually { $0?.contextID == 76 })
            _ = try await rig.store.updateSession(rig.session.id) { $0.workItem = nil }
            #expect(await isTold(rig, "\(Self.page) \(Self.start)"))
            await rig.store.setHostSettings(HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true, browserIssueSection: false))
            #expect(await isTold(rig, " "))
            click(rig, by: name, action: "start")
            rig.emit(BrowserHostEventName.ctx, ["id": "77"])
            #expect(await rig.eventually { $0?.contextID == 77 })
            rig.hub.publish(.daemonStopping(DaemonStopping(restart: false)))
            var actions = 0
            loop: for await event in events {
                switch event.event {
                case .browserSectionAction: actions += 1
                case .daemonStopping: break loop
                default: break
                }
            }
            #expect(actions == 0)
        }
    }
}
