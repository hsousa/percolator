import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import Percolator_Dev

/// Settings > Agents (#457): one row per provider the host lists, what it says about each, and which binary paths it edits.
@Suite(.timeLimit(.minutes(1))) struct AgentsPaneModelTests {
    static let claude = ProviderInfo(id: .claude, displayName: "Claude", available: true, version: "2.1.0")
    static let codex = ProviderInfo(
        id: .codex, displayName: "Codex", available: false, unavailableReason: "Can't find codex", unavailableKind: .notFound,
        searchedPath: ["~/bin", "/usr/bin"])
    static let alias = ProviderInfo(id: "alt", displayName: "Alt", available: false)

    @Test func rowsFollowTheHostsOrderWithStatusAndPath() {
        let model = AgentsPaneModel(providers: [Self.claude, Self.codex], binaryPaths: [.codex: "/opt/codex"])
        #expect(model.rows.map(\.id) == [.claude, .codex])
        #expect(model.rows[0].status == "Available · 2.1.0")
        #expect(model.rows[0].available)
        #expect(model.rows[0].binaryPath == "")
        #expect(model.rows[1].status == "Codex wasn't found on PATH.")
        #expect(model.rows[1].searched == "~/bin, /usr/bin")
        #expect(model.rows[1].binaryPath == "/opt/codex")
        #expect(!model.isLoading)
    }

    @Test func onlyClaudeAndCodexPathsAreEditable() {
        let model = AgentsPaneModel(providers: [Self.claude, Self.alias], binaryPaths: nil)
        #expect(model.rows[0].binaryPathKey == HostSettingKey.binaryPath(.claude))
        #expect(model.rows[1].binaryPathKey == nil)
        #expect(model.rows[1].status == "It can't run on this host right now.")
    }

    @Test func availableWithoutAVersionSaysAvailable() {
        let model = AgentsPaneModel(providers: [ProviderInfo(id: .claude, displayName: "Claude", available: true)], binaryPaths: [:])
        #expect(model.rows[0].status == "Available")
    }

    @Test func noProvidersYetIsLoading() {
        #expect(AgentsPaneModel(providers: [], binaryPaths: nil).isLoading)
    }

    /// A typed path is sent trimmed; blank removes it.
    /// #668: Claude and Codex have host defaults (unset fields nil), another provider none.
    @Test func claudeAndCodexHaveHostDefaults() {
        let model = AgentsPaneModel(
            providers: [Self.claude, Self.codex, Self.alias], binaryPaths: nil, agentDefaults: [.claude: AgentSettings(model: "opus")])
        #expect(model.rows[0].agentDefaults == AgentSettings(model: "opus"))
        #expect(model.rows[1].agentDefaults == AgentSettings())
        #expect(model.rows[2].agentDefaults == nil)
        #expect(AgentsPaneModel.value(forDefault: "high") == .string("high"))
        #expect(AgentsPaneModel.value(forDefault: nil) == .unset)
    }

    @Test func pathValueTrimsAndBlankUnsets() {
        #expect(AgentsPaneModel.value(forPath: "  ~/bin/claude ") == .string("~/bin/claude"))
        #expect(AgentsPaneModel.value(forPath: "   ") == .unset)
    }
}
