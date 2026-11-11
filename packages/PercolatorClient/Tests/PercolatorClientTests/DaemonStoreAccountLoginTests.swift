import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreAccountLoginTests {
    nonisolated static let link = "https://claude.ai/oauth/authorize?code=true&state=s"

    private func connected(_ responder: @escaping @Sendable (Request) -> Response) async -> (DaemonStore, ScriptedLink) {
        let link = ScriptedLink(welcome: Fixtures.welcome(), responder: responder)
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return (store, link)
    }

    private nonisolated static func answering(_ request: Request) -> Response {
        switch request {
        case .accountLogin: .accountLoginURL(link)
        case .accountLoginSubmitCode, .accountLoginCancel: .accepted
        default: .failure(ProtocolError(code: .invalidRequest, message: "unexpected"))
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func startingReturnsTheLinkAndWaits() async throws {
        let (store, link) = await connected(Self.answering)
        let url = try await store.startAccountLogin("work", isNew: true)
        #expect(url.absoluteString == Self.link)
        #expect(store.accountLogins["work"] == .waiting)
        #expect(link.intents == [.accountLogin(AccountLoginParams(accountID: "work", isNewAccount: true))])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func eventsDriveTheLoginState() async throws {
        let (store, link) = await connected(Self.answering)
        _ = try await store.startAccountLogin("work", isNew: false)
        link.emit(1, .accountLoginNeedsCode(AccountTarget(accountID: "work")))
        await waitUntil { store.accountLogins["work"] == .needsCode }
        link.emit(2, .accountLoginResult(AccountLoginResult(accountID: "work", ok: true)))
        await waitUntil { store.accountLogins["work"] == .finished(error: nil) }
        link.emit(3, .accountLoginResult(AccountLoginResult(accountID: "home", ok: false, error: "Invalid code")))
        await waitUntil { store.accountLogins["home"] == .finished(error: "Invalid code") }
        link.emit(4, .accountLoginResult(AccountLoginResult(accountID: "spare", ok: false)))
        await waitUntil { store.accountLogins["spare"] == .finished(error: String(localized: "The sign-in failed.")) }
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func submittingAndCancellingSendTheirRequestsAndCancelClearsTheState() async throws {
        let (store, link) = await connected(Self.answering)
        _ = try await store.startAccountLogin("work", isNew: false)
        try await store.submitAccountLoginCode("work", code: "abc")
        #expect(store.accountLogins["work"] == .waiting)
        try await store.cancelAccountLogin("work")
        #expect(store.accountLogins["work"] == nil)
        #expect(link.intents == [
            .accountLogin(AccountLoginParams(accountID: "work", isNewAccount: false)),
            .accountLoginSubmitCode(AccountLoginCodeParams(accountID: "work", code: "abc")),
            .accountLoginCancel(AccountTarget(accountID: "work")),
        ])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aSubmittedCodeIsCheckedAndAskingAgainRejectsIt() async throws {
        let (store, link) = await connected(Self.answering)
        _ = try await store.startAccountLogin("work", isNew: false)
        link.emit(1, .accountLoginNeedsCode(AccountTarget(accountID: "work")))
        await waitUntil { store.accountLogins["work"] == .needsCode }

        try await store.submitAccountLoginCode("work", code: "wrong")
        #expect(store.accountLogins["work"] == .checkingCode)
        link.emit(2, .accountLoginNeedsCode(AccountTarget(accountID: "work")))
        await waitUntil { store.accountLogins["work"] == .codeRejected }

        try await store.submitAccountLoginCode("work", code: "right")
        #expect(store.accountLogins["work"] == .checkingCode)
        link.emit(3, .accountLoginResult(AccountLoginResult(accountID: "work", ok: true)))
        await waitUntil { store.accountLogins["work"] == .finished(error: nil) }
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aRefusedSubmitRestoresTheState() async throws {
        let refusal = ProtocolError(code: .invalidRequest, message: "ended")
        let (store, link) = await connected { request in
            if case .accountLoginSubmitCode = request { .failure(refusal) } else { Self.answering(request) }
        }
        _ = try await store.startAccountLogin("work", isNew: false)
        link.emit(1, .accountLoginNeedsCode(AccountTarget(accountID: "work")))
        await waitUntil { store.accountLogins["work"] == .needsCode }
        await #expect(throws: refusal) { try await store.submitAccountLoginCode("work", code: "abc") }
        #expect(store.accountLogins["work"] == .needsCode)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aLinkThatIsntHTTPIsRefusedAndItsLoginCancelled() async throws {
        let (store, link) = await connected { request in
            switch request {
            case .accountLogin: .accountLoginURL("file:///etc/passwd")
            default: .accepted
            }
        }
        await #expect(throws: ClientError.unexpectedResponse) { try await store.startAccountLogin("work", isNew: false) }
        #expect(store.accountLogins["work"] == nil)
        #expect(link.intents.last == .accountLoginCancel(AccountTarget(accountID: "work")))
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aReconnectClearsEveryLogin() async throws {
        let first = ScriptedLink(welcome: Fixtures.welcome(seq: 0), responder: Self.answering)
        let second = ScriptedLink(welcome: Fixtures.welcome(seq: 5))
        let connector = ScriptedConnector()
        connector.enqueue(first)
        connector.enqueue(second)
        let gate = SleepGate()
        let store = DaemonStore(connector: connector, sleep: gate.sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        _ = try await store.startAccountLogin("work", isNew: true)
        first.emit(1, .accountLoginNeedsCode(AccountTarget(accountID: "work")))
        await waitUntil { store.accountLogins["work"] == .needsCode }

        first.drop()
        await waitUntil { store.connection == .reconnecting(attempt: 1) }
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") && store.lastSeq == 5 }
        #expect(store.accountLogins.isEmpty)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)), arguments: [
        ("javascript:alert(1)", false), ("https:", false), ("HTTPS://claude.ai/x", true), ("http://localhost:1/x", true),
    ])
    func onlyAbsoluteHTTPLinksAreOpened(link: String, accepted: Bool) async throws {
        let (store, fake) = await connected { request in
            if case .accountLogin = request { .accountLoginURL(link) } else { .accepted }
        }
        if accepted {
            _ = try await store.startAccountLogin("work", isNew: false)
            #expect(store.accountLogins["work"] == .waiting)
        } else {
            await #expect(throws: ClientError.unexpectedResponse) { try await store.startAccountLogin("work", isNew: false) }
            #expect(store.accountLogins["work"] == nil)
            #expect(fake.intents.last == .accountLoginCancel(AccountTarget(accountID: "work")))
        }
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func eventsThatOvertakeTheAnswerAreNotOverwrittenByWaiting() async throws {
        final class Holder: @unchecked Sendable {
            var link: ScriptedLink?
            var store: DaemonStore?
        }
        let holder = Holder()
        for failed in [false, true] {
            let link = ScriptedLink(welcome: Fixtures.welcome(), responder: Self.answering, beforeAnswering: { request in
                guard case .accountLogin = request else { return }
                if failed {
                    holder.link?.emit(1, .accountLoginResult(AccountLoginResult(accountID: "work", ok: false, error: "Nope")))
                } else {
                    holder.link?.emit(1, .accountLoginNeedsCode(AccountTarget(accountID: "work")))
                }
                let expected: AccountLoginState = failed ? .finished(error: "Nope") : .needsCode
                while await MainActor.run(body: { holder.store?.accountLogins["work"] }) != expected { do { try await Task.sleep(for: .milliseconds(5)) } catch { break } }
            })
            holder.link = link
            let connector = ScriptedConnector()
            connector.enqueue(link)
            let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
            holder.store = store
            store.start()
            await waitUntil { store.connection == .connected(daemonVersion: "test") }
            _ = try await store.startAccountLogin("work", isNew: false)
            #expect(store.accountLogins["work"] == (failed ? .finished(error: "Nope") : .needsCode))
            await store.stop()
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func daemonFailuresPropagateAndLeaveTheStateAlone() async throws {
        let refusal = ProtocolError(code: .invalidRequest, message: "no")
        let (store, _) = await connected { _ in .failure(refusal) }
        await #expect(throws: refusal) { try await store.startAccountLogin("work", isNew: false) }
        #expect(store.accountLogins["work"] == nil)
        await #expect(throws: refusal) { try await store.submitAccountLoginCode("work", code: "x") }
        await store.stop()

        let (second, _) = await connected { request in
            switch request {
            case .accountLogin: .accountLoginURL(Self.link)
            default: .failure(refusal)
            }
        }
        _ = try await second.startAccountLogin("work", isNew: false)
        await #expect(throws: refusal) { try await second.cancelAccountLogin("work") }
        #expect(second.accountLogins["work"] == .waiting)
        await second.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aWrongKindOfAnswerIsUnexpected() async throws {
        let (store, _) = await connected { _ in .project(Fixtures.project()) }
        await #expect(throws: ClientError.unexpectedResponse) { try await store.startAccountLogin("work", isNew: false) }
        #expect(store.accountLogins["work"] == nil)
        await #expect(throws: ClientError.unexpectedResponse) { try await store.submitAccountLoginCode("work", code: "x") }
        await #expect(throws: ClientError.unexpectedResponse) { try await store.cancelAccountLogin("work") }
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func finishedLoginsOfRemovedAccountsArePruned() async throws {
        let (store, link) = await connected(Self.answering)
        link.emit(1, .accountsUpdated([Account(id: "kept", label: "kept", createdAt: Date(timeIntervalSince1970: 0)), Account(id: "gone", label: "gone", createdAt: Date(timeIntervalSince1970: 0))]))
        await waitUntil { store.accounts.count == 2 }
        _ = try await store.startAccountLogin("gone", isNew: true)
        _ = try await store.startAccountLogin("kept", isNew: false)
        link.emit(2, .accountLoginResult(AccountLoginResult(accountID: "gone", ok: false, error: "x")))
        link.emit(3, .accountLoginNeedsCode(AccountTarget(accountID: "kept")))
        await waitUntil { store.accountLogins["gone"] != .waiting && store.accountLogins["kept"] == .needsCode }
        link.emit(4, .accountsUpdated([Account(id: "kept", label: "kept", createdAt: Date(timeIntervalSince1970: 0))]))
        await waitUntil { store.accounts.count == 1 }
        #expect(store.accountLogins == ["kept": .needsCode])
        await store.stop()
    }
}
