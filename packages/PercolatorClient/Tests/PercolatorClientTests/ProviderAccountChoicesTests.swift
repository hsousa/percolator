import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct ProviderAccountChoicesTests {
    static let codex: ProviderID = "codex"
    static let claudeInfo = ProviderInfo(id: .claude, displayName: "Claude", available: true)
    static let codexInfo = ProviderInfo(id: codex, displayName: "Codex", available: true)
    static let goneInfo = ProviderInfo(id: "gone", displayName: "Gone", available: false, unavailableReason: "not installed")

    static func account(_ id: String, _ label: String, provider: String = "claude", email: String? = nil, needsReauth: Bool = false) -> Account {
        Account(id: id, provider: provider, label: label, email: email, needsReauth: needsReauth, createdAt: Date(timeIntervalSince1970: 0))
    }

    static let accounts = [
        account("default", "System", email: "me@x.com"),
        account("default:codex", "System", provider: "codex"),
        account("work", "Work", email: "w@x.com"),
        account("cx", "CodexWork", provider: "codex"),
    ]

    private func groups(
        offersInherit: Bool = true, selection: ProviderAccountChoice = .init(provider: .claude, accountID: nil),
        providers: [ProviderInfo] = [claudeInfo, codexInfo], accounts: [Account] = accounts, globals: [ProviderID: AccountID] = [:]
    ) -> [ProviderAccountGroup] {
        ProviderAccountChoices.groups(providers: providers, accounts: accounts, globalDefaults: globals, offersInherit: offersInherit, selection: selection)
    }

    @Test func eachAvailableProviderGetsInheritSystemAndItsOwnAccounts() {
        let result = groups()
        #expect(result.map(\.id) == [.claude, Self.codex])
        #expect(result[0].rows.map(\.title) == ["Use global default (System)", "System", "Work"])
        #expect(result[1].rows.map(\.title) == ["Use global default (System)", "System", "CodexWork"])
        #expect(result[0].rows.map(\.choice.accountID) == [nil, "default", "work"])
        #expect(result[1].rows.map(\.choice.accountID) == [nil, "default:codex", "cx"])
        #expect(result[0].rows[1].caption == "me@x.com")
        #expect(result[0].rows[2].caption == "w@x.com")
    }

    @Test func theInheritRowNamesTheProvidersGlobalDefault() {
        let result = groups(globals: [Self.codex: "cx"])
        #expect(result[1].rows[0].title == "Use global default (CodexWork)")
        #expect(result[0].rows[0].title == "Use global default (System)")
    }

    @Test func noInheritRowWhenNotOffered() {
        let result = groups(offersInherit: false)
        #expect(result[0].rows.map(\.title) == ["System", "Work"])
    }

    @Test func aSignedOutSystemAccountSaysSoAndCarriesTheFlag() {
        let signedOut = [Self.account("default", "System", needsReauth: true)]
        let row = groups(providers: [Self.claudeInfo], accounts: signedOut)[0].rows[1]
        #expect(row.caption == "Signed out")
        #expect(row.needsReauth)
    }

    @Test func aSystemRowBeforeTheDaemonListsItStillExists() {
        let row = groups(providers: [Self.claudeInfo], accounts: [])[0].rows[1]
        #expect(row.title == "System")
        #expect(row.choice.accountID == "default")
        #expect(row.caption == nil)
    }

    @Test func anUnavailableCurrentProviderIsAppendedAndAnUnlistedOneToo() {
        let gone = groups(selection: .init(provider: "gone", accountID: nil), providers: [Self.claudeInfo, Self.goneInfo])
        #expect(gone.map(\.id) == [.claude, "gone"])
        let ghost = groups(selection: .init(provider: "ghost", accountID: nil))
        #expect(ghost.map(\.id) == [.claude, Self.codex, "ghost"])
        #expect(ghost.last?.provider.available == false)
        // Only a listed provider can be set up in Settings > Agents.
        #expect(ghost.map(\.isListed) == [true, true, false])
        #expect(gone.map(\.isListed) == [true, true])
    }

    /// #457: an unavailable provider is never dropped: it stays in the host's order, disabled (but for the current pick)
    /// and says why.
    @Test func anUnavailableProviderStaysListedDisabledWithItsReason() {
        let notFound = ProviderInfo(id: "gone", displayName: "Gone", available: false, unavailableKind: .notFound, searchedPath: ["/usr/bin"])
        let result = groups(providers: [notFound, Self.claudeInfo])
        #expect(result.map(\.id) == ["gone", .claude])
        #expect(result[0].unavailableReason == "Gone wasn't found on PATH.")
        #expect(result[1].unavailableReason == nil)
        let selection = ProviderAccountChoice(provider: .claude, accountID: nil)
        #expect(result[0].rows.allSatisfy { !result[0].isSelectable($0, selection: selection) })
        #expect(result[1].rows.allSatisfy { result[1].isSelectable($0, selection: selection) })
        let picked = ProviderAccountChoice(provider: "gone", accountID: Account.systemID(for: "gone"))
        #expect(result[0].rows.filter { result[0].isSelectable($0, selection: picked) }.map(\.choice) == [picked])
        #expect(groups(providers: [Self.goneInfo])[0].unavailableReason == "not installed")
        #expect(groups(providers: [ProviderInfo(id: "x", displayName: "X", available: false)])[0].unavailableReason == "It can't run on this host right now.")
    }

    @Test func aDanglingAccountGetsAnUnavailableRow() {
        let result = groups(selection: .init(provider: .claude, accountID: "removed"))
        #expect(result[0].rows.last?.isUnavailable == true)
        #expect(result[0].rows.last?.choice.accountID == "removed")
        #expect(result[1].rows.allSatisfy { !$0.isUnavailable })
    }

    @Test func closedLabelDropsWhatTheHostDoesNotNeed() {
        let two = groups()
        let work = ProviderAccountChoice(provider: .claude, accountID: "work")
        let label = ProviderAccountChoices.closedLabel(groups: two, selection: work)
        #expect(label.provider?.id == .claude)
        #expect(label.account == "Work")
        // Only System on offer: no account part.
        let bare = groups(providers: [Self.claudeInfo, Self.codexInfo], accounts: [Self.accounts[0], Self.accounts[1]])
        #expect(ProviderAccountChoices.closedLabel(groups: bare, selection: .init(provider: Self.codex, accountID: "default:codex")).account == nil)
        // One provider: no provider part.
        let one = groups(providers: [Self.claudeInfo])
        let single = ProviderAccountChoices.closedLabel(groups: one, selection: work)
        #expect(single.provider == nil)
        #expect(single.account == "Work")
        #expect(ProviderAccountChoices.closedLabel(groups: [], selection: work) == (nil, nil))
    }

    @Test func aProjectsSelectionNormalisesSystemIDs() {
        func project(_ provider: ProviderID?, _ account: AccountID?) -> Project {
            Project(id: ProjectID(host: HostID(rawValue: "h"), local: "p"), name: "d", path: "/p", isGitRepository: false,
                    defaultAccountID: account, defaultProvider: provider)
        }
        #expect(ProviderAccountChoices.selection(of: project(nil, nil)) == .init(provider: .claude, accountID: nil))
        #expect(ProviderAccountChoices.selection(of: project(Self.codex, "default")) == .init(provider: Self.codex, accountID: "default:codex"))
        #expect(ProviderAccountChoices.selection(of: project(Self.codex, "default:codex")) == .init(provider: Self.codex, accountID: "default:codex"))
        #expect(ProviderAccountChoices.selection(of: project(.claude, "default:codex")) == .init(provider: .claude, accountID: nil))
        #expect(ProviderAccountChoices.selection(of: project(.claude, "work")) == .init(provider: .claude, accountID: "work"))
    }

    @Test func projectDefaultParamsSendNilProviderForClaude() {
        let id = ProjectID(host: HostID(rawValue: "h"), local: "p")
        #expect(ProviderAccountChoices.projectDefaultParams(.init(provider: .claude, accountID: nil), projectID: id)
            == SetProjectDefaultParams(projectID: id, provider: nil, accountID: nil))
        #expect(ProviderAccountChoices.projectDefaultParams(.init(provider: Self.codex, accountID: "cx"), projectID: id)
            == SetProjectDefaultParams(projectID: id, provider: Self.codex, accountID: "cx"))
    }

    @Test func newSessionStartsOnTheProjectsDefaultElseTheGlobalElseSystem() {
        func project(_ provider: ProviderID?, _ account: AccountID?) -> Project {
            Project(id: ProjectID(host: HostID(rawValue: "h"), local: "p"), name: "d", path: "/p", isGitRepository: false,
                    defaultAccountID: account, defaultProvider: provider)
        }
        let providers = [Self.claudeInfo, Self.codexInfo]
        func pick(_ p: Project, globals: [ProviderID: AccountID] = [:], providers: [ProviderInfo] = providers) -> ProviderAccountChoice {
            ProviderAccountChoices.newSessionSelection(project: p, providers: providers, accounts: Self.accounts, globalDefaults: globals)
        }
        #expect(pick(project(nil, nil)) == .init(provider: .claude, accountID: "default"))
        #expect(pick(project(Self.codex, "cx")) == .init(provider: Self.codex, accountID: "cx"))
        #expect(pick(project(Self.codex, nil), globals: [Self.codex: "cx"]) == .init(provider: Self.codex, accountID: "cx"))
        // A global default that isn't listed (removed) falls to System.
        #expect(pick(project(.claude, nil), globals: [.claude: "ghost"]) == .init(provider: .claude, accountID: "default"))
        // An unavailable default provider falls back to Claude, and its account default is not carried over.
        #expect(pick(project("gone", "cx"), providers: [Self.claudeInfo, Self.goneInfo]) == .init(provider: .claude, accountID: "default"))
        // Nothing listed yet: Claude.
        #expect(pick(project(nil, nil), providers: []).provider == .claude)
        // First available when Claude isn't.
        let noClaude = ProviderInfo(id: .claude, displayName: "Claude", available: false)
        #expect(pick(project(nil, nil), providers: [noClaude, Self.codexInfo]).provider == Self.codex)
    }

    @Test func systemWordingInAccountDisplay() {
        #expect(AccountDisplay.label(for: nil, in: []) == "System")
        #expect(AccountDisplay.label(for: "default:codex", in: []) == "System")
        #expect(AccountDisplay.label(for: "ghost", in: []) == "Unavailable account")
        #expect(AccountDisplay.status(for: "default:codex", in: []) == .ok)
        // A System pin of any provider is "the default" when the project has none.
        #expect(!AccountDisplay.showsBadge(for: "default:codex", projectDefault: nil, globalDefault: nil, in: []))
        #expect(AccountDisplay.showsBadge(for: "work", projectDefault: nil, globalDefault: nil, in: []))
    }
}

@Suite(.timeLimit(.minutes(1))) struct SystemStatusPerProviderTests {
    private let codex: ProviderID = "codex"

    private func accounts(claudeSignedOut: Bool) -> [Account] {
        [
            Account(id: "default", provider: "claude", label: "System", needsReauth: claudeSignedOut, createdAt: Date(timeIntervalSince1970: 0)),
            Account(id: "default:codex", provider: "codex", label: "System", createdAt: Date(timeIntervalSince1970: 0)),
        ]
    }

    @Test func aCodexSessionOnSystemDoesNotTakeClaudesSignedOutState() {
        let list = accounts(claudeSignedOut: true)
        #expect(AccountDisplay.status(for: nil, in: list, provider: .claude) == .needsReauth)
        #expect(AccountDisplay.status(for: nil, in: list, provider: codex) == .ok)
        #expect(AccountDisplay.status(for: "default", in: list, provider: codex) == .ok)
        #expect(AccountDisplay.status(for: "default:codex", in: list, provider: codex) == .ok)
        let session = Fixtures.session("s", in: Fixtures.project("p"))
        var codexSession = session
        for index in codexSession.agents.indices { codexSession.agents[index].provider = codex }
        #expect(!ProviderAccounts.showsBadge(for: codexSession.agents[0], projectDefault: nil, globalDefaults: [:], in: list))
        #expect(ProviderAccounts.showsBadge(for: session.agents[0], projectDefault: nil, globalDefaults: [:], in: list))
    }
}
