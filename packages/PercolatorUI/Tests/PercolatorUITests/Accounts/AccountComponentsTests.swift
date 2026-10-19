import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite struct AccountComponentsTests {
    static func account(
        _ id: String, label: String, email: String? = nil, needsReauth: Bool = false
    ) -> Account {
        Account(
            id: id, label: label, email: email, needsReauth: needsReauth, createdAt: Date(timeIntervalSince1970: 0))
    }

    @Test func defaultComesFirstWithNilID() {
        let entries = AccountPickerModel.entries(accounts: [Self.account("work", label: "Work")])
        #expect(entries.count == 2)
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

    @Test func theDefaultAccountsTagIsNil() {
        #expect(AccountPickerModel.tag(for: Account.defaultID) == nil)
        #expect(AccountPickerModel.tag(for: nil) == nil)
        #expect(AccountPickerModel.tag(for: "work") == "work")
    }

    @MainActor @Test func aLockedPickerIsDisabledWithTheLockGlyph() {
        let locked = AccountPicker(accounts: [], selection: .constant(nil), isLocked: true)
        #expect(locked.isDisabled)
        #expect(locked.showsLockGlyph)
        let open = AccountPicker(accounts: [], selection: .constant("work"))
        #expect(!open.isDisabled)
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

    @Test func theDefaultRowsDetailIsItsDirectory() {
        #expect(AccountRowModel(account: nil).detail == "Uses ~/.claude")
    }

    @Test func rowActionsDefaultHasNone() {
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
