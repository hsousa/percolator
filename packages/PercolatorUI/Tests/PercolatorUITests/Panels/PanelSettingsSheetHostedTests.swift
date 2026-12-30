#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// A panel tab's settings sheet (#1568), hosted: it reads the panel, then lays out the form in every state. Picking a level,
/// typing and Reset are `PanelTabUITests` on both platforms.
@MainActor @Suite(.timeLimit(.minutes(1))) struct PanelSettingsSheetHostedTests {
    private nonisolated static let host = HostID(rawValue: "h")
    private nonisolated static let project = ProjectID(host: host, local: "p")
    private nonisolated static let key = PanelTabKey(session: SessionID(host: host, local: "s"), tab: PanelTabID(host: host, local: "t"))

    /// Answers `panel.list` with `panels`.
    private final class Link: DaemonLink, Sendable {
        let welcome: Welcome
        let events = AsyncStream<SequencedEvent> { _ in }
        let panels: Response
        let imageHosts: [String]

        init(settings: ProjectSettings?, panels: Response, imageHosts: [String]) {
            self.imageHosts = imageHosts
            var project = Project(id: PanelSettingsSheetHostedTests.project, name: "p", path: "/p", isGitRepository: true)
            project.settings = settings
            var session = Session(
                id: PanelSettingsSheetHostedTests.key.session, projectID: project.id, name: "s", workspace: .root, status: .idle, agents: [],
                createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0))
            session.panelTabs = [PanelTab(id: PanelSettingsSheetHostedTests.key.tab, panel: "prs", props: ["limit": .number(7)])]
            welcome = Welcome(
                protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: PanelSettingsSheetHostedTests.host,
                snapshot: Snapshot(projects: [project], sessions: [session]), seq: 0)
            self.panels = panels
        }

        func request(_ request: Request) async throws -> Response {
            if case .panelList = request { return panels }
            if case .panelView(let target) = request {
                var view = PanelView(sessionID: target.sessionID, tabID: target.tabID)
                view.imageHosts = imageHosts
                return .panelView(view)
            }
            return .accepted
        }

        func close() async {}
    }

    private struct Connector: DaemonConnecting {
        let link: Link
        func connect() async throws -> any DaemonLink { link }
    }

    private func panel() -> PanelInfo {
        var info = PanelInfo(name: "prs", source: .host, folder: "/panels/prs", propFields: [PanelProp(name: "limit", defaultValue: .number(10))])
        info.refresh = PanelRefreshInfo(every: nil, hidden: .backoff)
        return info
    }

    /// Hosts the sheet over `panels` until it left `loading`, and answers its phase and the laid out content's height.
    private func shown(_ panels: Response, settings: ProjectSettings? = nil, imageHosts: [String] = []) async throws -> (phase: PanelSettingsSheetModel.Phase, height: CGFloat) {
        let store = DaemonStore(connector: Connector(link: Link(settings: settings, panels: panels, imageHosts: imageHosts)))
        store.start()
        #expect(await waitFor { store.session(Self.key.session) != nil })
        let model = try #require(PanelSettingsSheetModel(store: store, key: Self.key))
        let window = TestWindow(width: 560, height: 700)
        window.contentView = NSHostingView(rootView: PanelSettingsSheet(model: model) {})
        window.show()
        #expect(await waitFor { if case .loading = model.phase { false } else { model.imageHosts == imageHosts } })
        await runMainLoop(for: 0.1)
        var views = window.contentView.map { [$0] } ?? []
        var height: CGFloat = 0
        while let view = views.popLast() {
            if let scroll = view as? NSScrollView, let document = scroll.documentView { height = max(height, document.frame.height) }
            views += view.subviews
        }
        window.close()
        await runMainLoop(for: 0.05)
        await store.stop()
        return (model.phase, height)
    }

    @Test func theSheetDrawsTheFormOfAPanelItFindsAndSaysWhenItIsGone() async throws {
        let mine = PanelSettings(refresh: .paused, every: 300, props: ["limit": .number(5)])
        let layers = PanelSettingLayers(user: mine, shared: PanelSettings(every: 60, props: ["limit": .number(6)]), sharedApplied: false)
        let full = try await shown(.panels([panel()]), settings: ProjectSettings(panels: ["prs": layers]))
        guard case .loaded = full.phase else { Issue.record("not loaded: \(full.phase)"); return }
        let gone = try await shown(.panels([]))
        guard case .missing = gone.phase else { Issue.record("not missing: \(gone.phase)"); return }
        let refused = try await shown(.failure(ProtocolError(code: .unsupported, message: "no")))
        guard case .failed = refused.phase else { Issue.record("not failed: \(refused.phase)"); return }
        #expect(gone.height < full.height && refused.height < full.height, "\(gone.height) \(refused.height) \(full.height)")
        let images = try await shown(.panels([panel()]), settings: ProjectSettings(panels: ["prs": layers]), imageHosts: ["img.example.com"])
        #expect(images.height > full.height, "the hosts whose images load, with Remove")
        var broken = panel()
        broken.propFields = nil
        broken.error = "panel.json is missing"
        #expect(try await shown(.panels([broken])).height < full.height, "a panel that doesn't load has no refresh to set")
    }

    private func refusal(_ text: String) -> ProtocolError { ProtocolError(code: .invalidRequest, message: text) }

    /// A setting's newest write decides whether it shows a refusal; another setting's success never hides it.
    @Test func eachSettingsNewestWriteDecidesItsRefusal() async {
        let failures = PanelSettingsFailures()
        let (held, release) = AsyncStream.makeStream(of: Void.self)
        failures.run("a") { [error = refusal("first")] in
            for await _ in held { break }
            throw error
        }
        failures.run("b") {}
        release.yield()
        await failures.settle()
        #expect(failures.message?.contains("first") == true, "another setting's save hid the refusal")
        failures.run("b") { [error = refusal("second")] in throw error }
        await failures.settle()
        #expect(failures.message?.contains("second") == true)
        failures.run("b") {}
        await failures.settle()
        #expect(failures.message?.contains("first") == true)

        // An older write of the same setting answering late changes nothing.
        let (late, end) = AsyncStream.makeStream(of: Void.self)
        failures.run("a") { [error = refusal("late")] in
            for await _ in late { break }
            throw error
        }
        failures.run("a") {}
        #expect(await waitFor { failures.message == nil })
        end.yield()
        await failures.settle()
        #expect(failures.message == nil)
    }

    /// Done sends what is typed: it closes once that is saved, stays to say why it wasn't, and closes the second time.
    @Test func doneStaysOpenWhenWhatIsTypedWasntSaved() async {
        let failures = PanelSettingsFailures()
        let drafts = PanelSettingsDrafts()
        let id = UUID()
        var text = "5"
        var answer: ProtocolError?
        var sent: [String] = []
        drafts.add(id, text: { text }, commit: {
            guard text != "abc" else { return false }
            sent.append(text)
            failures.run("limit") { [answer] in if let answer { throw answer } }
            return true
        })
        #expect(await drafts.finish(failures) && sent == ["5"])

        text = "abc"
        #expect(await !drafts.finish(failures), "a value it can't take closed the sheet")
        #expect(await drafts.finish(failures), "the person can't leave")
        text = "9"
        answer = refusal("no")
        #expect(await !drafts.finish(failures) && failures.message != nil)
        text = "8"
        answer = nil
        #expect(await drafts.finish(failures) && sent == ["5", "9", "8"])

        drafts.mark(id, unsaved: true)
        #expect(drafts.hasUnsaved)
        drafts.remove(id)
        #expect(!drafts.hasUnsaved)
    }
}
#endif
