import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import Percolator_Dev

@Suite(.timeLimit(.minutes(1))) struct AccountsGroupingTests {
    private func account(_ id: String, provider: String = "claude") -> Account {
        var account = Account(id: id, label: id, email: nil, createdAt: Date(timeIntervalSince1970: 0))
        account.provider = provider
        return account
    }

    private func info(_ id: String, available: Bool = true) -> ProviderInfo {
        ProviderInfo(id: ProviderID(id), displayName: id.capitalized, available: available)
    }

    @Test func groupsFollowTheHostOrderWithClaudeFirst() {
        let groups = AccountsGrouping.groups(
            accounts: [account("a"), account("b", provider: "codex")], providers: [info("codex"), info("claude")])
        #expect(groups.map(\.id.rawValue) == ["claude", "codex"])
        #expect(groups[1].accounts.map(\.id) == ["b"])
    }

    @Test func anUnlistedProviderWithAccountsGetsAnUnknownGroup() {
        let groups = AccountsGrouping.groups(accounts: [account("x", provider: "gemini")], providers: [info("claude")])
        #expect(groups.map(\.id.rawValue) == ["claude", "gemini"])
        #expect(groups[1].provider == .unknown(ProviderID("gemini")))
    }

    @Test func anUnavailableProviderWithoutAccountsIsOmittedButKeptWithThem() {
        let providers = [info("claude"), info("codex", available: false)]
        #expect(AccountsGrouping.groups(accounts: [], providers: providers).map(\.id.rawValue) == ["claude"])
        let kept = AccountsGrouping.groups(accounts: [account("c", provider: "codex")], providers: providers)
        #expect(kept.map(\.id.rawValue) == ["claude", "codex"])
    }

    @Test func showsGroupsNeedsTwo() {
        #expect(!AccountsGrouping.showsGroups(providers: [info("claude")], accounts: [account("a")]))
        #expect(!AccountsGrouping.showsGroups(providers: [], accounts: []))
        #expect(AccountsGrouping.showsGroups(providers: [info("claude"), info("codex")], accounts: []))
    }

    @Test func defaultSelectionIsDefaultWhenMissingDanglingOrForeign() {
        let accounts = [account("a"), account("b", provider: "codex")]
        let claude = ProviderID.claude
        #expect(AccountsGrouping.defaultSelection(provider: claude, defaultAccountIDs: [:], accounts: accounts) == nil)
        #expect(AccountsGrouping.defaultSelection(provider: claude, defaultAccountIDs: [claude: "gone"], accounts: accounts) == nil)
        #expect(AccountsGrouping.defaultSelection(provider: claude, defaultAccountIDs: [claude: "b"], accounts: accounts) == nil)
        #expect(AccountsGrouping.defaultSelection(provider: claude, defaultAccountIDs: [claude: "a"], accounts: accounts) == "a")
    }

    @Test func eachDefaultRowNamesItsOwnProvidersHome() {
        #expect(AccountsGrouping.defaultHome(for: .claude) == "~/.claude")
        #expect(AccountsGrouping.defaultHome(for: ProviderID("codex")) == "~/.codex")
        let groups = AccountsGrouping.groups(accounts: [], providers: [info("codex")])
        #expect(AccountsGrouping.soleProvider(groups: groups) == ProviderID("codex"))
        let mixed = AccountsGrouping.groups(accounts: [], providers: [info("claude"), info("codex")])
        #expect(AccountsGrouping.soleProvider(groups: mixed) == .claude)
        #expect(AccountsGrouping.soleProvider(groups: []) == .claude)
    }

    @Test func theSingleListFollowsItsSoleProvidersDefault() {
        let codex = ProviderID("codex")
        let defaults: [ProviderID: AccountID] = [.claude: "a", codex: "b"]
        #expect(AccountsGrouping.singleListDefault(provider: codex, defaultAccountIDs: defaults) == "b")
        #expect(AccountsGrouping.singleListDefault(provider: .claude, defaultAccountIDs: defaults) == "a")
        #expect(AccountsGrouping.singleListDefault(provider: codex, defaultAccountIDs: [.claude: "a"]) == nil)
        // The provider a default is set for: nil (Claude on the wire) only for Claude.
        #expect(AccountsGrouping.defaultProviderToSend(.claude) == nil)
        #expect(AccountsGrouping.defaultProviderToSend(codex) == codex)
    }

    @Test func loginProvidersAreTheAvailableOnesClaudeFirst() {
        let listed = AccountsGrouping.loginProviders([info("codex"), info("gemini", available: false), info("claude")])
        #expect(listed.map(\.id.rawValue) == ["claude", "codex"])
        #expect(AccountsGrouping.loginProviders([]).isEmpty)
    }

    @Test func theProviderPickerNeedsAnAddAndTwoAvailableProviders() {
        let two = [info("claude"), info("codex")]
        #expect(AccountsGrouping.showsProviderPicker(isAdd: true, available: two))
        #expect(!AccountsGrouping.showsProviderPicker(isAdd: false, available: two))
        #expect(!AccountsGrouping.showsProviderPicker(isAdd: true, available: [info("codex")]))
        #expect(!AccountsGrouping.showsProviderPicker(isAdd: true, available: []))
    }

    @Test func theLoginProviderIsTheAccountsThePickedOrTheOnlyAvailableOne() {
        let codex = ProviderID("codex")
        let two = [info("claude"), info("codex")]
        // Re-login: the account's own provider, whatever is picked.
        #expect(AccountsGrouping.loginProvider(existing: account("x", provider: "codex"), chosen: .claude, available: two) == codex)
        #expect(AccountsGrouping.loginProvider(existing: nil, chosen: codex, available: two) == codex)
        #expect(AccountsGrouping.loginProvider(existing: nil, chosen: nil, available: two) == .claude)
        // The picker is hidden with one available provider: that one, not Claude.
        #expect(AccountsGrouping.loginProvider(existing: nil, chosen: nil, available: [info("codex")]) == codex)
        // A pick that is no longer available falls back.
        #expect(AccountsGrouping.loginProvider(existing: nil, chosen: ProviderID("gone"), available: [info("codex")]) == codex)
        // Nothing reported: Claude.
        #expect(AccountsGrouping.loginProvider(existing: nil, chosen: nil, available: []) == .claude)
    }

    @Test func theCreatedAccountsProviderIsNilOnlyForAnUnaskedClaude() {
        let codex = ProviderID("codex")
        #expect(AccountsGrouping.createProvider(codex, pickerShown: false) == codex)
        #expect(AccountsGrouping.createProvider(.claude, pickerShown: false) == nil)
        #expect(AccountsGrouping.createProvider(.claude, pickerShown: true) == .claude)
        #expect(AccountsGrouping.createProvider(codex, pickerShown: true) == codex)
    }
}
