import Foundation
import PercolatorProtocol
import Testing

@testable import PercolatorClient

@Suite struct ProviderBadgeTests {
    static let codex = ProviderID("codex")
    static let host = HostID(rawValue: "h")

    static func agent(_ local: String, _ provider: ProviderID?) -> Agent {
        Agent(id: AgentID(host: host, local: local), conversationID: nil, previousConversationIDs: [], mode: .rendered, provider: provider)
    }

    static func session(_ agents: [Agent], status: SessionStatus = .idle) -> Session {
        let created = Date(timeIntervalSince1970: 0)
        return Session(
            id: SessionID(host: host, local: "s"), projectID: ProjectID(host: host, local: "p"), name: "n", workspace: .root,
            status: status, agents: agents, terminals: [], createdAt: created, lastActivityAt: created)
    }

    static func project(_ provider: ProviderID?) -> Project {
        Project(id: ProjectID(host: host, local: "p"), name: "demo", path: "/p", isGitRepository: false, defaultProvider: provider)
    }

    @Test func defaultModeIsDifferent() {
        #expect(ProviderBadgeMode.default == .different)
        #expect(ProviderBadgeMode(stored: nil) == .different)
        #expect(ProviderBadgeMode(stored: "garbage") == .different)
        #expect(ProviderBadgeMode(stored: "always") == .always)
        #expect(ProviderBadgeMode(stored: "never") == .never)
    }

    @Test func claudeSessionInClaudeProject() {
        let session = Self.session([Self.agent("a", nil)])
        let project = Self.project(nil)
        #expect(ProviderBadge.provider(for: session, project: project, mode: .different) == nil)
        #expect(ProviderBadge.provider(for: session, project: project, mode: .always) == .claude)
        #expect(ProviderBadge.provider(for: session, project: project, mode: .never) == nil)
    }

    @Test func codexAgentInCodexProject() {
        let session = Self.session([Self.agent("a", Self.codex)])
        let project = Self.project(Self.codex)
        #expect(ProviderBadge.provider(for: session, project: project, mode: .different) == nil)
        #expect(ProviderBadge.provider(for: session, project: project, mode: .always) == Self.codex)
        #expect(ProviderBadge.provider(for: session, project: project, mode: .never) == nil)
    }

    @Test func codexAgentInClaudeProject() {
        let session = Self.session([Self.agent("a", Self.codex)])
        for project in [Self.project(nil), Self.project(.claude), nil] {
            #expect(ProviderBadge.provider(for: session, project: project, mode: .different) == Self.codex)
            #expect(ProviderBadge.provider(for: session, project: project, mode: .always) == Self.codex)
            #expect(ProviderBadge.provider(for: session, project: project, mode: .never) == nil)
        }
    }

    @Test func claudeAgentInCodexProjectIsDifferent() {
        let session = Self.session([Self.agent("a", .claude)])
        #expect(ProviderBadge.provider(for: session, project: Self.project(Self.codex), mode: .different) == .claude)
    }

    @Test func firstQualifyingAgentWins() {
        let other = ProviderID("gemini")
        let session = Self.session([Self.agent("a", nil), Self.agent("b", other), Self.agent("c", Self.codex)])
        let project = Self.project(nil)
        #expect(ProviderBadge.provider(for: session, project: project, mode: .different) == other)
        #expect(ProviderBadge.provider(for: session, project: project, mode: .always) == .claude)
    }

    @Test func noAgentsOrArchivedShowNothing() {
        let project = Self.project(nil)
        #expect(ProviderBadge.provider(for: Self.session([]), project: project, mode: .always) == nil)
        let archived = Self.session([Self.agent("a", Self.codex)], status: .archived)
        #expect(ProviderBadge.provider(for: archived, project: project, mode: .always) == nil)
        #expect(ProviderBadge.provider(for: archived, project: project, mode: .different) == nil)
    }

    @Test func unknownProviderShowsItsRawID() {
        let session = Self.session([Self.agent("a", ProviderID("mystery"))])
        #expect(ProviderBadge.provider(for: session, project: Self.project(nil), mode: .different) == ProviderID("mystery"))
        let label = ProviderBadge.Label(provider: ProviderID("mystery"), name: ProviderDisplay.name(for: .unknown(ProviderID("mystery"))))
        #expect(label.name == "mystery")
        #expect(label.accessibilityID == "session-provider-mystery")
    }

    @Test func theLabelCarriesTheProvidersIcon() {
        let info = ProviderInfo(id: Self.codex, displayName: "Codex", available: true, icon: "codex")
        #expect(ProviderBadge.label(for: Self.codex, info: info).icon.assetName == "codex")
        #expect(ProviderBadge.label(for: ProviderID("zed"), info: nil).icon == ProviderIcon(assetName: nil, symbol: "z.square.fill"))
    }

    @Test func theMarkNeedsTwoRegisteredProviders() {
        #expect(!ProviderBadge.isShown(registeredProviders: 0))
        #expect(!ProviderBadge.isShown(registeredProviders: 1))
        #expect(ProviderBadge.isShown(registeredProviders: 2))
    }
}
