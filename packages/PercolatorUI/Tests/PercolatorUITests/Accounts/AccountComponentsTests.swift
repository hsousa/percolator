import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct AccountComponentsTests {
    static func account(
        _ id: String, label: String, email: String? = nil, needsReauth: Bool = false
    ) -> Account {
        Account(
            id: id, label: label, email: email, needsReauth: needsReauth, createdAt: Date(timeIntervalSince1970: 0))
    }

    @Test func defaultComesFirstWithNilID() throws {
        let entries = AccountPickerModel.entries(accounts: [Self.account("work", label: "Work")])
        try #require(entries.count == 2)
        #expect(entries[0].accountID == nil)
        #expect(entries[0].needsReauth == false)
        #expect(entries[1].accountID == "work")
        #expect(entries[1].title == "Work")
    }

    @Test func emptyListHasOnlyDefault() {
        #expect(AccountPickerModel.entries(accounts: []).map(\.accountID) == [nil])
    }

    @Test func subtitleIsEmailAndReauthFlagCarries() {
        let entries = AccountPickerModel.entries(accounts: [
            Self.account("a", label: "A", email: "a@x.com", needsReauth: true),
            Self.account("b", label: "B"),
        ])
        #expect(entries[1].subtitle == "a@x.com")
        #expect(entries[1].needsReauth)
        #expect(entries[2].subtitle == nil)
        #expect(!entries[2].needsReauth)
    }

    @Test func aSelectionNamingNoListedAccountGetsAnUnavailableEntry() {
        let accounts = [Self.account("work", label: "Work")]
        let entries = AccountPickerModel.entries(accounts: accounts, selection: "gone")
        #expect(entries.map(\.accountID) == [nil, "work", "gone"])
        #expect(entries[2].isUnavailable)
        #expect(entries[2].title == "Unavailable account")
        #expect(!entries[0].isUnavailable && !entries[1].isUnavailable)
    }

    @Test func listedDefaultAndNilSelectionsAddNoEntry() {
        let accounts = [Self.account("work", label: "Work")]
        for selection: AccountID? in [nil, Account.defaultID, "work"] {
            #expect(AccountPickerModel.entries(accounts: accounts, selection: selection).map(\.accountID) == [nil, "work"])
        }
    }

    @Test func projectEntriesStartWithInheritThenDefaultThenAccounts() {
        let accounts = [Self.account("work", label: "Work"), Self.account("home", label: "Home")]
        let entries = AccountPickerModel.projectEntries(accounts: accounts, selection: nil, global: "work")
        #expect(entries.map(\.accountID) == [nil, "default", "work", "home"])
        #expect(entries.map(\.isInherit) == [true, false, false, false])
        #expect(entries[0].title == "Use global default (Work)")
        #expect(entries[1].title == "System")
        #expect(Set(entries.map(\.id)).count == entries.count)
        #expect(entries.map(\.id) == ["inherit", "default", "work", "home"])
    }

    @Test func theInheritTitleNamesTheGlobalDefault() {
        let accounts = [Self.account("work", label: "Work")]
        #expect(AccountPickerModel.projectEntries(accounts: accounts, selection: nil, global: nil)[0].title == "Use global default (System)")
        #expect(AccountPickerModel.projectEntries(accounts: accounts, selection: nil, global: "gone")[0].title == "Use global default (Unavailable account)")
        #expect(AccountPickerModel.projectEntries(accounts: accounts, selection: nil, global: "default")[0].title == "Use global default (System)")
    }

    @Test func projectEntriesAddAnUnavailableEntryOnlyForADanglingSelection() {
        let accounts = [Self.account("work", label: "Work")]
        for selection: AccountID? in [nil, Account.defaultID, "work"] {
            #expect(AccountPickerModel.projectEntries(accounts: accounts, selection: selection, global: nil).count == 3)
        }
        let entries = AccountPickerModel.projectEntries(accounts: accounts, selection: "gone", global: nil)
        #expect(entries.map(\.accountID) == [nil, "default", "work", "gone"])
        #expect(entries[3].isUnavailable)
        #expect(entries[3].title == "Unavailable account")
    }

    @Test func projectEntriesDoNotDuplicateAListedDefaultAccount() {
        let accounts = [Self.account("default", label: "Default"), Self.account("work", label: "Work")]
        let entries = AccountPickerModel.projectEntries(accounts: accounts, selection: nil, global: nil)
        #expect(entries.map(\.id) == ["inherit", "default", "work"])
    }

    @Test func sessionEntriesKeepTheirIDsAndOrder() {
        let accounts = [Self.account("work", label: "Work")]
        let entries = AccountPickerModel.entries(accounts: accounts, selection: "gone")
        #expect(entries.map(\.id) == ["default", "work", "gone"])
        #expect(entries.map(\.isInherit) == [false, false, false])
    }

    @Test func newSessionStartsOnTheProjectDefaultElseTheGlobalDefault() {
        let accounts = [Self.account("work", label: "Work"), Self.account("home", label: "Home")]
        func pick(_ project: AccountID?, _ global: AccountID?) -> AccountID? {
            AccountPickerModel.newSessionSelection(projectDefault: project, globalDefault: global, accounts: accounts)
        }
        #expect(pick(nil, nil) == nil)
        #expect(pick(nil, "work") == "work")
        #expect(pick("home", "work") == "home")
        // An explicit Default on the project wins over the global account.
        #expect(pick(Account.defaultID, "work") == nil)
        #expect(pick(nil, Account.defaultID) == nil)
    }

    @Test func newSessionStartsOnDefaultWhenTheDefaultAccountIsGone() {
        let accounts = [Self.account("work", label: "Work")]
        #expect(AccountPickerModel.newSessionSelection(projectDefault: nil, globalDefault: "gone", accounts: accounts) == nil)
        #expect(AccountPickerModel.newSessionSelection(projectDefault: "gone", globalDefault: "work", accounts: accounts) == nil)
    }

    @Test func theChoiceIsOfferedWithAccountsOrAnyDefault() {
        let work = [Self.account("work", label: "Work")]
        #expect(!AccountPickerModel.offersChoice(accounts: [], projectDefault: nil, globalDefault: nil))
        #expect(AccountPickerModel.offersChoice(accounts: work, projectDefault: nil, globalDefault: nil))
        #expect(AccountPickerModel.offersChoice(accounts: [], projectDefault: Account.defaultID, globalDefault: nil))
        #expect(AccountPickerModel.offersChoice(accounts: [], projectDefault: nil, globalDefault: "gone"))
    }

    @MainActor @Test func anEntryRowAddsTheEmailOnlyWhenAsked() {
        let entry = AccountPickerModel.entries(accounts: [Self.account("w", label: "Work", email: "w@x.com")])[1]
        #expect(AccountPickerEntryRow(entry: entry).text == "Work (w@x.com)")
        #expect(AccountPickerEntryRow(entry: entry, showsSubtitle: false).text == "Work")
        #expect(AccountPickerEntryRow(entry: AccountPickerModel.entries(accounts: [])[0]).text == "System")
    }

    @Test func theDefaultAccountsTagIsNil() {
        #expect(AccountPickerModel.tag(for: Account.defaultID) == nil)
        #expect(AccountPickerModel.tag(for: nil) == nil)
        #expect(AccountPickerModel.tag(for: "work") == "work")
    }

    @MainActor @Test func aLockedPickerStaysEnabledAndShowsTheLockGlyph() {
        let locked = AccountPicker(accounts: [], selection: .constant(nil), isLocked: true)
        #expect(locked.showsLockGlyph)
        let open = AccountPicker(accounts: [], selection: .constant("work"))
        #expect(!open.showsLockGlyph)
    }

    @Test func rowDetailJoinsTheKnownParts() {
        func detail(email: String?, org: String?, plan: String?) -> String? {
            var account = Self.account("a", label: "A", email: email)
            account.orgName = org
            account.subscriptionType = plan
            return AccountRowModel(account: account).detail
        }
        #expect(detail(email: "a@x.com", org: "Acme", plan: "max") == "a@x.com · Acme · max")
        #expect(detail(email: "a@x.com", org: nil, plan: "pro") == "a@x.com · pro")
        #expect(detail(email: nil, org: "Acme", plan: nil) == "Acme")
        #expect(detail(email: "a@x.com", org: "", plan: nil) == "a@x.com")
        #expect(detail(email: nil, org: nil, plan: nil) == nil)
        #expect(detail(email: "", org: "", plan: "") == nil)
    }

    /// ADR 0054: System has its own sign-in; only its settings come from the provider's home.
    @Test func theDefaultRowsDetailIsWhereItsSettingsComeFrom() {
        #expect(AccountRowModel(account: nil).detail == "Settings from ~/.claude")
        #expect(AccountRowModel(account: nil, defaultHome: "~/.codex").detail == "Settings from ~/.codex")
    }

    @Test func theSystemRowsDetailAddsItsSignInState() {
        let signedIn = Self.account("default", label: "System", email: "me@x.com")
        #expect(AccountRowModel(account: nil, system: signedIn).detail == "Settings from ~/.claude · Signed in as me@x.com")
        var signedOut = Self.account("default", label: "System")
        signedOut.needsReauth = true
        #expect(AccountRowModel(account: nil, system: signedOut).detail == "Settings from ~/.claude · Signed out")
        // Unknown (no reader, or not read yet): just where its settings come from.
        #expect(AccountRowModel(account: nil, system: Self.account("default:codex", label: "System"), defaultHome: "~/.codex").detail
            == "Settings from ~/.codex")
    }

    /// System signs in like any account (ADR 0054) but is never renamed, refreshed by hand or removed. It offers sign-in only once the daemon read it signed out (or a turn found its login gone): a state not read
    /// yet, or a login without an email (a Codex API key), never starts a sign-in that would replace a working one.
    @Test func theSystemRowOffersSignInOnlyWhenSignedOut() {
        let signedIn = AccountRowModel(account: nil, system: Self.account("default", label: "System", email: "me@x.com"))
        #expect(signedIn.actions.isEmpty)
        #expect(!signedIn.showsNeedsSignIn)
        let unknown = AccountRowModel(account: nil, system: Self.account("default", label: "System"))
        #expect(unknown.actions.isEmpty, "not read yet, or signed in without an email")
        let signedOut = AccountRowModel(account: nil, system: Self.account("default", label: "System", needsReauth: true))
        #expect(signedOut.actions == [.relogin])
        #expect(signedOut.reloginTitle == "Sign In", "never signed in here")
        let expired = AccountRowModel(account: nil, system: Self.account("default", label: "System", email: "me@x.com", needsReauth: true))
        #expect(expired.actions == [.relogin])
        #expect(expired.reloginTitle == "Re-login")
        #expect(expired.showsNeedsSignIn)
    }

    @Test func rowActionsDefaultWithoutASystemEntryHasNone() {
        #expect(AccountRowModel(account: nil).actions.isEmpty)
    }

    @Test func rowActionsOfferSignInUntilTheAccountHasSignedIn() {
        let signedIn = AccountRowModel(account: Self.account("a", label: "A", email: "a@x.com"))
        #expect(signedIn.actions == [.rename, .refresh, .remove])
        let never = AccountRowModel(account: Self.account("a", label: "A"))
        #expect(never.actions == [.rename, .relogin, .refresh, .remove])
        #expect(never.reloginTitle == "Sign In")
        let expired = AccountRowModel(account: Self.account("a", label: "A", email: "a@x.com", needsReauth: true))
        #expect(expired.actions == [.rename, .relogin, .refresh, .remove])
        #expect(expired.reloginTitle == "Re-login")
    }
}
