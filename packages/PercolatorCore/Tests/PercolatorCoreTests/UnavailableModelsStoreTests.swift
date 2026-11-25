import Foundation
import PercolatorProtocol
import Testing

@testable import PercolatorCore

/// `HostSettings.unavailableModels` (#814): the store's own memory list, kept over every resolve and published on change.
@Suite(.timeLimit(.minutes(1))) struct UnavailableModelsStoreTests {
    private let settings = HostSettings(autoName: .init(enabled: true, model: ["m"]), xcslotShims: true)

    private func makeStore() throws -> (StateStore, EventHub, TempDir) {
        let temp = try TempDir()
        let hub = EventHub()
        return (StateStore(paths: PercolatorPaths(root: temp.url), hub: hub), hub, temp)
    }

    @Test func aRefusedModelIsPublishedOnceAndKeptOverAResolve() async throws {
        let (store, hub, temp) = try makeStore()
        defer { temp.remove() }
        await store.setHostSettings(settings)
        var events = hub.subscribe().makeAsyncIterator()
        await store.recordUnavailableModel("claude-old", provider: .claude)
        await store.recordUnavailableModel("claude-old", provider: .claude)
        let event = await events.next()
        guard case let .hostSettingsUpdated(published)? = event?.event else { Issue.record("expected host.settings, got \(String(describing: event))"); return }
        #expect(published.unavailableModels == [.claude: ["claude-old"]])
        // A resolve (which knows nothing of the list) keeps it.
        var resolved = settings
        resolved.xcslotShims = false
        await store.setHostSettings(resolved)
        #expect(await store.hostSettings?.unavailableModels == [.claude: ["claude-old"]])
        #expect(await store.hostSettings?.xcslotShims == false)
    }

    @Test func aModelThatRanLeavesTheListAndAnEmptyListIsNone() async throws {
        let (store, _, temp) = try makeStore()
        defer { temp.remove() }
        await store.setHostSettings(settings)
        await store.recordUnavailableModel("a", provider: .claude)
        await store.recordUnavailableModel("b", provider: .codex)
        await store.clearUnavailableModel("a", provider: .claude)
        #expect(await store.hostSettings?.unavailableModels == [.codex: ["b"]])
        await store.clearUnavailableModel("b", provider: .codex)
        #expect(await store.hostSettings?.unavailableModels == nil)
        // Clearing what isn't listed changes nothing.
        await store.clearUnavailableModel("z", provider: .claude)
        #expect(await store.hostSettings?.unavailableModels == nil)
    }

    @Test func aModelRefusedBeforeTheFirstResolveIsInIt() async throws {
        let (store, _, temp) = try makeStore()
        defer { temp.remove() }
        await store.recordUnavailableModel("a", provider: .claude)
        #expect(await store.hostSettings == nil)
        await store.setHostSettings(settings)
        #expect(await store.hostSettings?.unavailableModels == [.claude: ["a"]])
    }

    @Test func theListIsBoundedPerProviderDroppingTheOldest() async throws {
        let (store, _, temp) = try makeStore()
        defer { temp.remove() }
        await store.setHostSettings(settings)
        for index in 0...StateStore.maxUnavailableModels { await store.recordUnavailableModel("m\(index)", provider: .claude) }
        let list = try #require(await store.hostSettings?.unavailableModels?[.claude])
        #expect(list.count == StateStore.maxUnavailableModels)
        #expect(list.first == "m1")
    }
}
