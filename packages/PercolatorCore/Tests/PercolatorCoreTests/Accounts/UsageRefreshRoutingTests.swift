import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// #826: `usage.refresh` names a usage key; `AccountService` hands it to the key's provider's prober, an unknown key to nobody.
@Suite(.timeLimit(.minutes(1))) struct UsageRefreshRoutingTests {
    private final class Calls: Sendable {
        let list = Mutex<[String]>([])
        func record(_ id: AccountID, _ provider: ProviderID) { list.withLock { $0.append("\(id) \(provider.rawValue)") } }
        var all: [String] { list.withLock { $0 } }
    }

    @Test func eachKeyGoesToItsProvidersProber() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let calls = Calls()
        let service = f.accountService(systemProviders: [.claude, .codex], onUsageRefresh: { calls.record($0, $1) })
        let work = try await service.create(label: "Work")
        let codex = try await service.create(label: "Codex", provider: .codex)
        await service.refreshUsage(Account.defaultID)
        await service.refreshUsage(Account.systemID(for: .codex))
        await service.refreshUsage(work.id)
        await service.refreshUsage(codex.id)
        #expect(calls.all == ["default claude", "default:codex codex", "\(work.id) claude", "\(codex.id) codex"])
    }

    @Test func anUnknownKeyOrUnregisteredSystemProviderGoesNowhere() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let calls = Calls()
        let service = f.accountService(systemProviders: [.claude], onUsageRefresh: { calls.record($0, $1) })
        await service.refreshUsage("gone")
        await service.refreshUsage(Account.systemID(for: .codex))
        #expect(calls.all.isEmpty)
    }

    @Test func theRequestIsAcceptedAndRouted() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let calls = Calls()
        let handler = RequestHandler(
            manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals,
            accounts: f.accountService(onUsageRefresh: { calls.record($0, $1) }), hostID: ManagerFixture.host, gate: .test
        )
        #expect(await handler.handle(.usageRefresh(AccountTarget(accountID: Account.defaultID))) == .accepted)
        #expect(await handler.handle(.usageRefresh(AccountTarget(accountID: "gone"))) == .accepted, "never an error for a popover")
        #expect(calls.all == ["default claude"])
    }
}
