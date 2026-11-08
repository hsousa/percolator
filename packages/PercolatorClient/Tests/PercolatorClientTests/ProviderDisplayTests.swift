import Foundation
import PercolatorProtocol
import Testing

@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct ProviderDisplayTests {
    static let codex = ProviderID("codex")

    @Test func effectiveClaudeBuiltInForNilUnreportedAndUnavailable() {
        #expect(ProviderInfo.effective(nil) == .claudeBuiltIn)
        #expect(ProviderInfo.effective(.unknown(.claude)) == .claudeBuiltIn)
        let missing = ProviderInfo(id: .claude, displayName: "Claude", available: false, unavailableReason: "no binary")
        let effective = ProviderInfo.effective(missing)
        #expect(effective.backgroundTasks && effective.cost && effective.terminalHandoff && effective.slashCommands)
        #expect(effective.usageURL?.absoluteString == "https://claude.ai/settings/usage")
    }

    @Test func effectiveKeepsTheReportedInfo() {
        let claude = ProviderInfo(
            id: .claude, displayName: "Claude", available: true, backgroundTasks: false, cost: false,
            usageURL: URL(string: "https://example.com/u"), icon: "custom")
        #expect(ProviderInfo.effective(claude) == claude)
        let codex = ProviderInfo(id: Self.codex, displayName: "Codex", available: true)
        #expect(ProviderInfo.effective(codex) == codex)
        // Another provider that isn't available offers nothing: no built-in fallback.
        let gone = ProviderInfo.unknown(Self.codex)
        #expect(ProviderInfo.effective(gone) == gone)
        #expect(!ProviderInfo.effective(gone).backgroundTasks)
    }

    @Test func effectiveFillsClaudesIconFromAnOlderDaemon() {
        let older = ProviderInfo(id: .claude, displayName: "Claude", available: true)
        #expect(ProviderInfo.effective(older).icon == "claude")
        let custom = ProviderInfo(id: .claude, displayName: "Claude", available: true, usageURL: ProviderInfo.claudeBuiltIn.usageURL, icon: "mine")
        #expect(ProviderInfo.effective(custom).icon == "mine")
    }

    @Test func effectiveFillsClaudesUsageLinkFromAnOlderDaemon() {
        // A v39 daemon from before `usageURL` reports Claude available without it: the link stays.
        let older = ProviderInfo(id: .claude, displayName: "Claude", available: true, usageWindows: true)
        #expect(ProviderInfo.effective(older).usageURL == ProviderInfo.claudeBuiltIn.usageURL)
        #expect(ProviderInfo.effective(older).displayName == "Claude")
        let explicit = URL(string: "https://example.com/usage")
        let custom = ProviderInfo(id: .claude, displayName: "Claude", available: true, usageURL: explicit)
        #expect(ProviderInfo.effective(custom).usageURL == explicit)
        let codex = ProviderInfo(id: Self.codex, displayName: "Codex", available: true)
        #expect(ProviderInfo.effective(codex).usageURL == nil)
    }

    @Test func tasksGating() {
        #expect(TasksGating.isEnabled(provider: nil))
        #expect(TasksGating.isEnabled(provider: .unknown(.claude)))
        #expect(!TasksGating.isEnabled(provider: ProviderInfo(id: Self.codex, displayName: "Codex", available: true)))
        #expect(TasksGating.isEnabled(provider: ProviderInfo(id: Self.codex, displayName: "Codex", available: true, backgroundTasks: true)))
        #expect(!TasksGating.isEnabled(provider: ProviderInfo(id: .claude, displayName: "Claude", available: true, backgroundTasks: false)))
    }

    @Test func tasksGatedAndTabContent() {
        let codex = ProviderInfo(id: Self.codex, displayName: "Codex", available: true)
        #expect(TasksGating.gated("x", provider: nil) == "x")
        #expect(TasksGating.gated("x", provider: .unknown(.claude)) == "x")
        #expect(TasksGating.gated("x", provider: codex) == nil)
        #expect(TasksGating.gated(String?.none, provider: nil) == nil)
        #expect(TasksGating.tabContent(provider: nil) == .list)
        #expect(TasksGating.tabContent(provider: codex) == .unavailable(providerName: "Codex"))
        let noTasks = ProviderInfo(id: .claude, displayName: "Claude", available: true, backgroundTasks: false)
        #expect(TasksGating.tabContent(provider: noTasks) == .unavailable(providerName: "Claude"))
    }

    @Test func showsCost() {
        #expect(ProviderInfo.showsCost(nil))
        #expect(ProviderInfo.showsCost(.unknown(.claude)))
        #expect(!ProviderInfo.showsCost(ProviderInfo(id: Self.codex, displayName: "Codex", available: true, cost: false)))
        #expect(ProviderInfo.showsCost(ProviderInfo(id: Self.codex, displayName: "Codex", available: true, cost: true)))
        #expect(!ProviderInfo.showsCost(ProviderInfo(id: .claude, displayName: "Claude", available: true, cost: false)))
    }

    @Test func badgeProviderFollowsThePinnedAccount() {
        let now = Date(timeIntervalSince1970: 0)
        let accounts = [
            Account(id: "a", provider: "codex", label: "A", createdAt: now),
            Account(id: "b", label: "B", createdAt: now),
        ]
        let claudeAgent = Agent(id: AgentID(host: HostID(rawValue: "h"), local: "1"), conversationID: nil, previousConversationIDs: [])
        #expect(ProviderDisplay.badgeProvider(accountID: "a", accounts: accounts, agents: [claudeAgent]) == Self.codex)
        #expect(ProviderDisplay.badgeProvider(accountID: "b", accounts: accounts, agents: []) == .claude)
        // Missing account: the first agent's provider; none: Claude.
        let other = Agent(id: AgentID(host: HostID(rawValue: "h"), local: "2"), conversationID: nil, previousConversationIDs: [], provider: Self.codex)
        #expect(ProviderDisplay.badgeProvider(accountID: "gone", accounts: accounts, agents: [other]) == Self.codex)
        #expect(ProviderDisplay.badgeProvider(accountID: nil, accounts: accounts, agents: []) == .claude)
        #expect(ProviderDisplay.claudeName == ProviderDisplay.name(for: nil))
    }

    @Test func names() {
        #expect(ProviderDisplay.name(for: nil) == "Claude")
        #expect(ProviderDisplay.name(for: .unknown(.claude)) == "Claude")
        #expect(ProviderDisplay.name(for: ProviderInfo(id: Self.codex, displayName: "Codex", available: true)) == "Codex")
        #expect(ProviderDisplay.name(for: ProviderInfo(id: Self.codex, displayName: "  ", available: true)) == "codex")
        #expect(ProviderDisplay.name(for: .unknown("gemini")) == "gemini")
    }

    @Test func namesAreSanitized() {
        func named(_ raw: String) -> String {
            ProviderDisplay.name(for: ProviderInfo(id: Self.codex, displayName: raw, available: true))
        }
        #expect(named("Co\u{202E}dex") == "Codex")
        #expect(named("\u{2066}Codex\u{2069}\u{200F}") == "Codex")
        #expect(named("Co\ndex\u{0007}") == "Codex")
        #expect(named("  \u{0000}\u{202D} ") == "codex")
        #expect(named("") == "codex")
        let long = named(String(repeating: "x", count: 500))
        #expect(long.count == ProviderDisplay.maxNameLength)
        #expect(named(String(repeating: "y", count: ProviderDisplay.maxNameLength) + "   tail").count == ProviderDisplay.maxNameLength)
    }

    @Test func homes() {
        #expect(ProviderDisplay.home(for: .claude) == "~/.claude")
        #expect(ProviderDisplay.home(for: Self.codex) == "~/.codex")
        #expect(ProviderDisplay.home(for: "my-agent_2") == "~/.my-agent_2")
        for odd in ["", "a/b", "..", ".", "a b", "~", "x\n", "é"] {
            #expect(ProviderDisplay.home(for: ProviderID(odd)) == ProviderDisplay.genericHome, "\(odd.debugDescription)")
        }
        #expect(ProviderDisplay.home(for: ProviderID(String(repeating: "a", count: 65))) == ProviderDisplay.genericHome)
    }

    @Test func soleProvider() {
        #expect(ProviderDisplay.sole(of: []) == .claude)
        #expect(ProviderDisplay.sole(of: ["claude", "claude"]) == .claude)
        #expect(ProviderDisplay.sole(of: ["codex"]) == Self.codex)
        #expect(ProviderDisplay.sole(of: ["claude", "codex"]) == nil)
    }

    @Test func agentProvider() {
        let host = HostID(rawValue: "h")
        let created = Date(timeIntervalSince1970: 0)
        func session(_ local: String, agents: [Agent]) -> Session {
            Session(
                id: SessionID(host: host, local: local), projectID: ProjectID(host: host, local: "p"), name: "n", workspace: .root,
                status: .idle, agents: agents, terminals: [], createdAt: created, lastActivityAt: created)
        }
        let plain = Agent(id: AgentID(host: host, local: "a"), conversationID: nil, previousConversationIDs: [], mode: .rendered)
        var other = Agent(id: AgentID(host: host, local: "b"), conversationID: nil, previousConversationIDs: [], mode: .rendered)
        other.provider = Self.codex
        let sessions = [session("s1", agents: [plain]), session("s2", agents: [other])]
        #expect(ProviderDisplay.provider(ofAgent: plain.id, in: sessions) == .claude)
        #expect(ProviderDisplay.provider(ofAgent: other.id, in: sessions) == Self.codex)
        #expect(ProviderDisplay.provider(ofAgent: AgentID(host: host, local: "gone"), in: sessions) == nil)
    }
}
