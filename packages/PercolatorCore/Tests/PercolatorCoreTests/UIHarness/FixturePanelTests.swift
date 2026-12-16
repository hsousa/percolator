import Foundation
@testable import PercolatorClient
@testable import PercolatorCore
import PercolatorProtocol
@testable import PercolatorUIHarnessKit
import Testing

/// `FixtureSpec.panel` (#1422): a host panel in the fixture's home, opened as a tab of the root session, whose run
/// prints the spec's tree (the iOS panel UI tests draw it).
@Suite(.timeLimit(.minutes(2))) struct FixturePanelTests {
    static let tree = #"{"panelAPI":1,"badge":{"text":"3"},"body":{"kind":"list","sections":[{"id":"s","rows":[{"id":"r1","title":"Fix the crash"}]}]}}"#

    @Test func thePanelOpensInTheRootSessionAndDrawsTheTree() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fleet = try FixtureFleetTests.fleet(root: temp.url)
        let info = try await fleet.start(FixtureSpec(project: "app", panel: .init(name: "prs", title: "Pull requests", tree: Self.tree)))
        // Stopped however the checks end: no daemon outlives the test.
        let checks: Result<Void, any Error>
        do {
            try await Self.check(info, in: fleet)
            checks = .success(())
        } catch {
            checks = .failure(error)
        }
        #expect(await fleet.stop(info.id))
        try checks.get()
    }

    private static func check(_ info: FixtureInfo, in fleet: FixtureFleet) async throws {
        let daemon = try #require(await fleet.daemon(info.id))
        let (client, welcome) = try await DaemonClient.connect(socketPath: await daemon.socket, clientKind: .test)
        let root = try #require(welcome.snapshot.sessions.first { $0.id.description == info.sessions[0].id })
        let tab = try #require(root.panelTabs?.first)
        #expect(tab.panel == "prs")
        #expect(root.effectiveLayout.region(of: .panel(tab.id)) != nil, "the tab is placed")
        var view = PanelView(sessionID: root.id, tabID: tab.id)
        // A tab runs on its first `panel.view`; asked again until the run answered.
        _ = try await waitFor {
            if case .panelView(let answer) = try await client.request(.panelView(PanelTabTarget(sessionID: root.id, tabID: tab.id))) {
                view = answer
            }
            return view.tree != nil || view.error != nil
        }
        await client.close()
        #expect(view.error == nil, "\(view.error?.message ?? "")")
        guard case .list(let list)? = view.tree?.body else {
            Issue.record("the tree's list: \(String(describing: view.tree))")
            return
        }
        #expect(list.sections.first?.rows.map(\.title) == ["Fix the crash"])
        #expect(view.tree?.badge?.text == "3")
    }
}
