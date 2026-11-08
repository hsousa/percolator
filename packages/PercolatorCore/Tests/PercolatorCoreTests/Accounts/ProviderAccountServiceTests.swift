import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `account.create`/`account.setDefault` with a provider (#221), the events and the snapshot they feed.
@Suite(.timeLimit(.minutes(1))) struct ProviderAccountServiceTests {
    private static let codex: ProviderID = "codex"

    private func nextDefault(_ events: inout AsyncStream<SequencedEvent>.Iterator) async -> DefaultAccount? {
        while let event = await events.next() {
            if case let .accountsDefault(value) = event.event { return value }
        }
        return nil
    }

    @Test func createStoresTheRequestedProviderAndNilIsClaude() async throws {
        let f = try await ManagerFixture.make(); defer { f.temp.remove() }
        let service = f.accountService()
        let codex = try await service.create(label: "Personal", provider: Self.codex)
        let claude = try await service.create(label: "Work")
        #expect(codex.provider == "codex")
        #expect(claude.provider == "claude")
        #expect(await f.store.snapshot.accounts.map(\.provider) == ["codex", "claude"])
        await expectAccountError(.invalidRequest) { try await service.create(label: "Bad", provider: "../x") }
        #expect(await service.list().count == 2)
    }

    @Test(.timeLimit(.minutes(1))) func settingAProvidersDefaultAnswersAndPublishesWithTheProvider() async throws {
        let f = try await ManagerFixture.make(); defer { f.temp.remove() }
        let service = f.accountService()
        let codex = try await service.create(label: "Personal", provider: Self.codex)
        var events = f.hub.subscribe().makeAsyncIterator()

        let params = SetDefaultAccountParams(accountID: codex.id, provider: Self.codex)
        #expect(try await service.setDefault(params) == DefaultAccount(accountID: codex.id, provider: Self.codex))
        #expect(await nextDefault(&events) == DefaultAccount(accountID: codex.id, provider: Self.codex))
        // Claude's default (the old field) is untouched, and the snapshot has both shapes.
        #expect(await f.store.defaultAccountID == nil)
        let snapshot = await f.store.welcomeState().snapshot
        #expect(snapshot.defaultAccountIDs == [Self.codex: codex.id])
        #expect(snapshot.defaultAccountID == nil)

        try await service.remove(codex.id, force: false)
        #expect(await nextDefault(&events) == DefaultAccount(accountID: nil, provider: Self.codex))
        #expect(await f.store.welcomeState().snapshot.defaultAccountIDs.isEmpty)
    }

    @Test func aMismatchedDefaultIsRefusedAndPublishesNothing() async throws {
        let f = try await ManagerFixture.make(); defer { f.temp.remove() }
        let service = f.accountService()
        let claude = try await service.create(label: "Work")
        let start = f.hub.lastSeq
        await expectAccountError(.accountUnavailable) {
            try await service.setDefault(SetDefaultAccountParams(accountID: claude.id, provider: Self.codex))
        }
        #expect(f.hub.lastSeq == start)
        #expect(await f.store.welcomeState().snapshot.defaultAccountIDs.isEmpty)
    }

    @Test func claudesDefaultKeepsItsOriginalEventShapeAndFillsBothSnapshotFields() async throws {
        let f = try await ManagerFixture.make(); defer { f.temp.remove() }
        let service = f.accountService()
        let work = try await service.create(label: "Work")
        var events = f.hub.subscribe().makeAsyncIterator()
        #expect(try await service.setDefault(SetDefaultAccountParams(accountID: work.id)) == DefaultAccount(accountID: work.id, provider: nil))
        #expect(await nextDefault(&events) == DefaultAccount(accountID: work.id, provider: nil))
        let snapshot = await f.store.welcomeState().snapshot
        #expect(snapshot.defaultAccountID == work.id)
        #expect(snapshot.defaultAccountIDs == [.claude: work.id])
    }

    @Test(.timeLimit(.minutes(1))) func theStateStorePublishesOneEventPerChangedProviderInIDOrder() async throws {
        let f = try await ManagerFixture.make(); defer { f.temp.remove() }
        let accounts = [
            Account(id: "w", label: "W", createdAt: Date(timeIntervalSince1970: 1)),
            Account(id: "p", provider: "codex", label: "P", createdAt: Date(timeIntervalSince1970: 2)),
        ]
        await f.store.setAccounts(accounts, defaultAccountIDs: [:], revision: 1)
        var events = f.hub.subscribe().makeAsyncIterator()
        let start = f.hub.lastSeq

        await f.store.setAccounts(accounts, defaultAccountIDs: [.claude: "w", Self.codex: "p"], revision: 2)
        #expect(await events.next()?.event == .accountsDefault(DefaultAccount(accountID: "w")))
        #expect(await events.next()?.event == .accountsDefault(DefaultAccount(accountID: "p", provider: Self.codex)))
        #expect(f.hub.lastSeq == start + 2)

        // Only the provider that changed publishes.
        await f.store.setAccounts(accounts, defaultAccountIDs: [.claude: "w"], revision: 3)
        #expect(await events.next()?.event == .accountsDefault(DefaultAccount(accountID: nil, provider: Self.codex)))
        #expect(f.hub.lastSeq == start + 3)
    }

    @Test(.timeLimit(.minutes(1))) func theHandlerRoutesTheProviderOnCreateAndSetDefault() async throws {
        let f = try await ManagerFixture.make(); defer { f.temp.remove() }
        let h = RequestHandler(
            manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, accounts: f.accountService(),
            hostID: ManagerFixture.host, gate: .test
        )
        guard case let .account(codex) = await h.handle(.accountCreate(AccountCreateParams(label: "Personal", provider: Self.codex))) else {
            Issue.record("expected an account"); return
        }
        #expect(codex.provider == "codex")
        let set = SetDefaultAccountParams(accountID: codex.id, provider: Self.codex)
        #expect(await h.handle(.accountSetDefault(set)) == .defaultAccount(DefaultAccount(accountID: codex.id, provider: Self.codex)))
        guard case let .failure(error) = await h.handle(.accountSetDefault(SetDefaultAccountParams(accountID: codex.id))) else {
            Issue.record("expected a refusal"); return
        }
        #expect(error.code == .accountUnavailable)
    }
}
