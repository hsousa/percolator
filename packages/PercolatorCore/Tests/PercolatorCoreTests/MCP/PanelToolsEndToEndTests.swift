import Foundation
import Testing
import PercolatorClient
import PercolatorProtocol
@testable import PercolatorMCPKit
@testable import PercolatorCore

/// The panel tools (#1426) through `DaemonSession` against a real daemon (`ToolConnectionTests` rig with panels): an agent
/// lists, checks, opens and reads its own session's panels; another session's are refused by the daemon.
@Suite(.timeLimit(.minutes(1))) struct PanelToolsEndToEndTests {
    private typealias Rig = ToolConnectionTests.Rig

    private static func rig() async throws -> (Rig, URL) {
        let data = FileManager.default.temporaryDirectory.appending(path: "panel-e2e-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let rig = try await ToolConnectionTests.rig(panelData: data)
        try PanelFake.install(at: rig.f.paths.panels.appending(path: "prs", directoryHint: .isDirectory))
        try PanelFake.write(PanelFake.tree("Hello"), "out.json", in: data)
        return (rig, data)
    }

    private static func session(_ rig: Rig, claiming sessionID: SessionID? = nil) async throws -> DaemonSession {
        let scope = try rig.scope(of: rig.mine)
        let token = await rig.tokens.mint(scope: scope)
        return DaemonSession(socket: rig.socket, token: token, sessionID: sessionID ?? rig.mine.id, agentID: scope.agentID)
    }

    @Test func anAgentListsChecksOpensAndReadsItsPanels() async throws {
        let (rig, data) = try await Self.rig()
        defer {
            Task { await rig.teardown() }
            try? FileManager.default.removeItem(at: data)
        }
        let harness = MCPHarness(context: try await Self.session(rig))

        let listed = await harness.callTool(id: 1, "panel_list")
        #expect(listed.text?.contains(#"- "prs" titled "Fake" (host)"#) == true, "\(listed.text ?? "")")

        let checked = await harness.callTool(id: 2, "panel_check", arguments: #"{"id": "prs", "state": {"q": "x"}}"#)
        #expect(checked.isError == false, "\(checked.text ?? "")")
        #expect(checked.text?.contains("\n  empty \"Hello\"") == true, "\(checked.text ?? "")")
        #expect(await rig.f.store.session(rig.mine.id)?.panelTabs == nil)

        let opened = await harness.callTool(id: 3, "panel_open", arguments: #"{"id": "prs"}"#)
        #expect(opened.isError == false, "\(opened.text ?? "")")
        let tab = try #require(await rig.f.store.session(rig.mine.id)?.panelTabs?.first)
        #expect(opened.text?.hasPrefix("Opened panel:\(tab.id.local) (panel \"prs\") in main") == true, "\(opened.text ?? "")")

        var text = ""
        _ = await waitFor {
            text = await harness.callTool(id: 4, "panel_read", arguments: #"{"tab": "panel:\#(tab.id.local)"}"#).text ?? ""
            return text.contains("empty \"Hello\"")
        }
        #expect(text.hasPrefix(PanelTools.untrusted + "\npanel:\(tab.id.local): panel \"prs\""), "\(text)")
        await harness.finish()
    }

    @Test func anotherSessionsPanelsAreRefusedByTheDaemon() async throws {
        let (rig, data) = try await Self.rig()
        defer {
            Task { await rig.teardown() }
            try? FileManager.default.removeItem(at: data)
        }
        let harness = MCPHarness(context: try await Self.session(rig, claiming: rig.other.id))
        let listed = await harness.callTool(id: 1, "panel_list")
        #expect(listed.isError == true && listed.text == "panel.list is not allowed for this tool", "\(listed.text ?? "")")
        let checked = await harness.callTool(id: 2, "panel_check", arguments: #"{"id": "prs"}"#)
        #expect(checked.isError == true && checked.text == "panel.check is not allowed for this tool", "\(checked.text ?? "")")
        #expect(!FileManager.default.fileExists(atPath: data.appending(path: "runs").path))
        await harness.finish()
    }
}
