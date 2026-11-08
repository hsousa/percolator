import Foundation
import PercolatorProtocol
import Testing

@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct ProviderBadgeTests {
    static let codex = ProviderID("codex")
    static let host = HostID(rawValue: "h")

    /// Both providers available: the project's default is its effective one.
    static let providers = [
        ProviderInfo(id: .claude, displayName: "Claude", available: true),
        ProviderInfo(id: codex, displayName: "Codex", available: true),
    ]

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
        #expect(ProviderBadge.provider(for: session, project: project, providers: Self.providers, mode: .different) == nil)
        #expect(ProviderBadge.provider(for: session, project: project, providers: Self.providers, mode: .always) == .claude)
        #expect(ProviderBadge.provider(for: session, project: project, providers: Self.providers, mode: .never) == nil)
    }

    @Test func codexAgentInCodexProject() {
        let session = Self.session([Self.agent("a", Self.codex)])
        let project = Self.project(Self.codex)
        #expect(ProviderBadge.provider(for: session, project: project, providers: Self.providers, mode: .different) == nil)
        #expect(ProviderBadge.provider(for: session, project: project, providers: Self.providers, mode: .always) == Self.codex)
        #expect(ProviderBadge.provider(for: session, project: project, providers: Self.providers, mode: .never) == nil)
    }

    @Test func codexAgentInClaudeProject() {
        let session = Self.session([Self.agent("a", Self.codex)])
        for project in [Self.project(nil), Self.project(.claude), nil] {
            #expect(ProviderBadge.provider(for: session, project: project, providers: Self.providers, mode: .different) == Self.codex)
            #expect(ProviderBadge.provider(for: session, project: project, providers: Self.providers, mode: .always) == Self.codex)
            #expect(ProviderBadge.provider(for: session, project: project, providers: Self.providers, mode: .never) == nil)
        }
    }

    @Test func claudeAgentInCodexProjectIsDifferent() {
        let session = Self.session([Self.agent("a", .claude)])
        #expect(ProviderBadge.provider(for: session, project: Self.project(Self.codex), providers: Self.providers, mode: .different) == .claude)
    }

    @Test func firstQualifyingAgentWins() {
        let other = ProviderID("gemini")
        let session = Self.session([Self.agent("a", nil), Self.agent("b", other), Self.agent("c", Self.codex)])
        let project = Self.project(nil)
        #expect(ProviderBadge.provider(for: session, project: project, providers: Self.providers, mode: .different) == other)
        #expect(ProviderBadge.provider(for: session, project: project, providers: Self.providers, mode: .always) == .claude)
    }

    @Test func noAgentsOrArchivedShowNothing() {
        let project = Self.project(nil)
        #expect(ProviderBadge.provider(for: Self.session([]), project: project, providers: Self.providers, mode: .always) == nil)
        let archived = Self.session([Self.agent("a", Self.codex)], status: .archived)
        #expect(ProviderBadge.provider(for: archived, project: project, providers: Self.providers, mode: .always) == nil)
        #expect(ProviderBadge.provider(for: archived, project: project, providers: Self.providers, mode: .different) == nil)
    }

    @Test func unknownProviderShowsItsRawID() {
        let session = Self.session([Self.agent("a", ProviderID("mystery"))])
        #expect(ProviderBadge.provider(for: session, project: Self.project(nil), providers: Self.providers, mode: .different) == ProviderID("mystery"))
        let label = ProviderBadge.Label(provider: ProviderID("mystery"), name: ProviderDisplay.name(for: .unknown(ProviderID("mystery"))))
        #expect(label.name == "mystery")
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

    /// `different` compares against the effective default (#235): a Codex project whose Codex can't run starts sessions on
    /// Claude, so a Codex agent there is the odd one out and a Claude agent isn't.
    @Test func aDefaultThatCantRunBadgesAgainstClaude() {
        let down = [ProviderInfo(id: .claude, displayName: "Claude", available: true),
                    ProviderInfo(id: Self.codex, displayName: "Codex", available: false, unavailableReason: "codex not found")]
        let project = Self.project(Self.codex)
        let codexSession = Self.session([Self.agent("a", Self.codex)])
        let claudeSession = Self.session([Self.agent("a", nil)])
        #expect(ProviderBadge.provider(for: codexSession, project: project, providers: down, mode: .different) == Self.codex)
        #expect(ProviderBadge.provider(for: claudeSession, project: project, providers: down, mode: .different) == nil)
        // A default the host no longer lists at all reads the same.
        #expect(ProviderBadge.provider(for: claudeSession, project: project, providers: [down[0]], mode: .different) == nil)
        #expect(ProviderBadge.provider(for: codexSession, project: project, providers: [down[0]], mode: .different) == Self.codex)
    }
}
