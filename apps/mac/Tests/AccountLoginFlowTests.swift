import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import Percolator_Dev

@Suite(.timeLimit(.minutes(1))) struct AccountLoginFlowTests {
    private func account(_ id: AccountID, email: String? = nil) -> Account {
        Account(id: id, label: id.capitalized, email: email, createdAt: Date(timeIntervalSince1970: 0))
    }

    private func outcome(
        _ state: AccountLoginState?, isListed: Bool = true, wasListed: Bool = true
    ) -> AccountLoginFlow.Outcome {
        AccountLoginFlow.outcome(of: AccountLoginFlow.Observed(state: state, isListed: isListed), wasListed: wasListed)
    }

    @Test func theResultClosesOrFailsTheSheetAndAnythingElseKeepsItWaiting() {
        #expect(outcome(.finished(error: nil)) == .succeeded)
        #expect(outcome(.finished(error: "The sign-in timed out.")) == .failed("The sign-in timed out."))
        for state: AccountLoginState in [.waiting, .needsCode, .checkingCode, .codeRejected] {
            #expect(outcome(state) == .waiting)
        }
    }

    @Test func aStateClearedByAReconnectFailsTheSignIn() {
        guard case .failed(let message) = outcome(nil) else {
            Issue.record("a cleared state must fail the sign-in")
            return
        }
        #expect(message.contains("connection"))
    }

    @Test func anAccountRemovedWhileWaitingFailsTheSignIn() {
        for state: AccountLoginState in [.waiting, .needsCode, .checkingCode, .codeRejected] {
            guard case .failed(let message) = outcome(state, isListed: false) else {
                Issue.record("a removed account must fail the sign-in (\(state))")
                continue
            }
            #expect(message.contains("removed"))
        }
        // A just-created account the list doesn't show yet keeps waiting.
        #expect(outcome(.waiting, isListed: false, wasListed: false) == .waiting)
        // The daemon's own result wins: a failed new account is removed before its result arrives.
        #expect(outcome(.finished(error: "Bad code"), isListed: false) == .failed("Bad code"))
    }

    @Test func tryAgainCreatesANewAccountTheDaemonRemovedAgain() {
        #expect(AccountLoginFlow.retryRecreates(account: "work", created: true, accounts: []))
        #expect(AccountLoginFlow.retryRecreates(account: "work", created: true, accounts: [account("home")]))
        // Still there (the start failed before any result), or not the sheet's own: the same account signs in again.
        #expect(!AccountLoginFlow.retryRecreates(account: "work", created: true, accounts: [account("work")]))
        #expect(!AccountLoginFlow.retryRecreates(account: "work", created: false, accounts: []))
        #expect(!AccountLoginFlow.retryRecreates(account: nil, created: true, accounts: []))
    }

    @Test func onlyACreatedAccountWithoutAnEmailIsLeftBehind() {
        #expect(AccountLoginFlow.isLeftBehind("work", created: true, accounts: [account("work")]))
        let signedIn = account("work", email: "a@example.com")
        #expect(!AccountLoginFlow.isLeftBehind("work", created: true, accounts: [signedIn]))
        #expect(!AccountLoginFlow.isLeftBehind("work", created: true, accounts: []))
        // A re-login never removes the account it signs in.
        #expect(!AccountLoginFlow.isLeftBehind("work", created: false, accounts: [account("work")]))
    }

    @Test func aSignInStartedAfterTheSheetClosedIsStopped() {
        #expect(AccountLoginFlow.stopsStartedSignIn(isClosed: true, error: nil))
        #expect(!AccountLoginFlow.stopsStartedSignIn(isClosed: false, error: nil))
        // A cancelled request may have started a sign-in nobody follows.
        #expect(AccountLoginFlow.stopsStartedSignIn(isClosed: false, error: CancellationError()))
        #expect(AccountLoginFlow.stopsStartedSignIn(isClosed: true, error: CancellationError()))
        // A refusal started nothing.
        let refusal = ProtocolError(code: .launchFailed, message: "no claude")
        #expect(!AccountLoginFlow.stopsStartedSignIn(isClosed: true, error: refusal))
        #expect(!AccountLoginFlow.stopsStartedSignIn(isClosed: false, error: refusal))
    }

    @Test func onlyWebLinksOpenAndNeverUnderUITests() throws {
        let https = try #require(URL(string: "https://claude.ai/oauth/authorize?state=x"))
        #expect(AccountLoginFlow.opensInBrowser(https, isUITesting: false))
        #expect(AccountLoginFlow.opensInBrowser(try #require(URL(string: "HTTP://claude.ai/x")), isUITesting: false))
        #expect(!AccountLoginFlow.opensInBrowser(https, isUITesting: true))
        #expect(!AccountLoginFlow.opensInBrowser(try #require(URL(string: "file:///etc/passwd")), isUITesting: false))
        #expect(!AccountLoginFlow.opensInBrowser(try #require(URL(string: "javascript:alert(1)")), isUITesting: false))
    }
}
