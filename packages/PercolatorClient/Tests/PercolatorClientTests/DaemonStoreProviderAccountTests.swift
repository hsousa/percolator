import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// The per-provider global defaults and the provider-aware account requests (#221).
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreProviderAccountTests {
    private static let codex: ProviderID = "codex"

    private func connected(
        _ welcome: Welcome, _ handler: @escaping @Sendable (Request) -> Response = { _ in .failure(ProtocolError(code: .invalidRequest, message: "unexpected")) }
    ) async -> (DaemonStore, ScriptedLink) {
        let link = ScriptedLink(welcome: welcome, responder: handler)
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return (store, link)
    }

    @Test(.timeLimit(.minutes(1)))
    func theWelcomeFillsEachProvidersDefault() async {
        var welcome = Fixtures.welcome()
        welcome.snapshot.defaultAccountID = "work"
        welcome.snapshot.defaultAccountIDs = [.claude: "work", Self.codex: "personal"]
        let (store, _) = await connected(welcome)
        #expect(store.defaultAccountIDs == [.claude: "work", Self.codex: "personal"])
        #expect(store.defaultAccountID == "work")
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aWelcomeFromADaemonWithOnlyTheLegacyFieldIsClaudes() async {
        var welcome = Fixtures.welcome()
        welcome.snapshot.defaultAccountID = "work"
        let (store, _) = await connected(welcome)
        #expect(store.defaultAccountIDs == [.claude: "work"])
        #expect(store.defaultAccountID == "work")
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func theMapIsNotOverriddenByTheLegacyFieldAndAnEmptyWelcomeHasNone() async {
        var welcome = Fixtures.welcome()
        welcome.snapshot.defaultAccountID = "old"
        welcome.snapshot.defaultAccountIDs = [.claude: "new"]
        let (store, _) = await connected(welcome)
        #expect(store.defaultAccountID == "new")
        await store.stop()

        let (empty, _) = await connected(Fixtures.welcome())
        #expect(empty.defaultAccountIDs.isEmpty)
        #expect(empty.defaultAccountID == nil)
        await empty.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func theEventChangesOnlyTheNamedProviderAndNilMeansClaude() async {
        var welcome = Fixtures.welcome()
        welcome.snapshot.defaultAccountIDs = [.claude: "work", Self.codex: "personal"]
        let (store, link) = await connected(welcome)

        link.emit(1, .accountsDefault(DefaultAccount(accountID: nil, provider: Self.codex)))
        await waitUntil { store.defaultAccountIDs[Self.codex] == nil }
        // Removing the entry, not storing a nil value.
        #expect(store.defaultAccountIDs == [.claude: "work"])

        link.emit(2, .accountsDefault(DefaultAccount(accountID: "other")))
        await waitUntil { store.defaultAccountID == "other" }
        #expect(store.defaultAccountIDs == [.claude: "other"])

        link.emit(3, .accountsDefault(DefaultAccount(accountID: nil)))
        await waitUntil { store.defaultAccountID == nil }
        #expect(store.defaultAccountIDs.isEmpty)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func createAndSetDefaultSendTheProviderAndTheOldCallsStillSendNone() async throws {
        let account = Account(id: "p", provider: "codex", label: "P", createdAt: Date(timeIntervalSince1970: 0))
        let (store, link) = await connected(Fixtures.welcome()) { request in
            switch request {
            case .accountCreate: .account(account)
            case .accountSetDefault: .defaultAccount(DefaultAccount(accountID: "p", provider: "codex"))
            default: .failure(ProtocolError(code: .invalidRequest, message: "unexpected"))
            }
        }
        #expect(try await store.createAccount(label: "P", provider: Self.codex) == account)
        try await store.createAccount(label: "Q")
        try await store.setDefaultAccount("p", provider: Self.codex)
        try await store.setDefaultAccount("p")
        #expect(link.intents == [
            .accountCreate(AccountCreateParams(label: "P", provider: Self.codex)),
            .accountCreate(AccountCreateParams(label: "Q")),
            .accountSetDefault(SetDefaultAccountParams(accountID: "p", provider: Self.codex)),
            .accountSetDefault(SetDefaultAccountParams(accountID: "p")),
        ])
        // The mirror follows the event, never the answer.
        #expect(store.defaultAccountIDs.isEmpty)
        await store.stop()
    }
}
