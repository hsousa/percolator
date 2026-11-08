import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// The host's slash command descriptions and hints (#269): `StateStore.mergeSlashCommandDetails` keeps them per provider
/// (merged by name, never persisted) and publishes them with the host's names on `slashCommands`.
@Suite(.timeLimit(.minutes(1))) struct StateStoreSlashCommandDetailsTests {
    struct Rig {
        let temp: TempDir
        let hub: EventHub
        let state: StateStore
    }

    func rig() throws -> Rig {
        let temp = try TempDir()
        let paths = PercolatorPaths(root: temp.url)
        try paths.createDirectories()
        let hub = EventHub()
        return Rig(temp: temp, hub: hub, state: StateStore(paths: paths, hub: hub))
    }

    @Test func aMergePublishesOnceWithTheHostsNames() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        await r.state.setSlashCommands(provider: .claude, ["compact", "review"])
        var events = r.hub.subscribe().makeAsyncIterator()
        await r.state.mergeSlashCommandDetails(provider: .claude, [.init(name: "compact", description: "Compact")])
        #expect(await events.next()?.event == .slashCommandsUpdated(
            provider: .claude, names: ["compact", "review"], details: [.init(name: "compact", description: "Compact")]
        ))
        #expect(await r.state.slashCommandDetails == [.claude: [.init(name: "compact", description: "Compact")]])
        // The same details again: nothing changes, nothing is published.
        let seq = r.hub.lastSeq
        await r.state.mergeSlashCommandDetails(provider: .claude, [.init(name: "compact", description: "Compact")])
        await r.state.mergeSlashCommandDetails(provider: .claude, [.init(name: "/compact", description: " Compact\n")])
        #expect(r.hub.lastSeq == seq)
    }

    @Test func sameContentInAnotherOrderPublishesNothingAndKeepsTheList() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        let a = SlashCommandDetail(name: "a", description: "A")
        let b = SlashCommandDetail(name: "b", description: "B")
        await r.state.mergeSlashCommandDetails(provider: .claude, [a, b])
        let seq = r.hub.lastSeq
        let stored = await r.state.slashCommandDetails[.claude]
        await r.state.mergeSlashCommandDetails(provider: .claude, [b, a])
        #expect(r.hub.lastSeq == seq)
        #expect(await r.state.slashCommandDetails[.claude] == stored)
    }

    @Test func aChangedDescriptionStillPublishes() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        await r.state.mergeSlashCommandDetails(provider: .claude, [.init(name: "a", description: "A"), .init(name: "b", description: "B")])
        let seq = r.hub.lastSeq
        await r.state.mergeSlashCommandDetails(provider: .claude, [.init(name: "b", description: "B"), .init(name: "a", description: "A2")])
        #expect(r.hub.lastSeq == seq + 1)
        #expect(await r.state.slashCommandDetails[.claude]?.first { $0.name == "a" }?.description == "A2")
    }

    @Test func aNewerDetailReplacesItsNameAndKeepsTheOthers() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        await r.state.mergeSlashCommandDetails(provider: .claude, [
            .init(name: "a", description: "A"), .init(name: "b", description: "B", argumentHint: "<b>"),
        ])
        var events = r.hub.subscribe().makeAsyncIterator()
        await r.state.mergeSlashCommandDetails(provider: .claude, [.init(name: "b", description: "B2")])
        let merged: [SlashCommandDetail] = [.init(name: "b", description: "B2"), .init(name: "a", description: "A")]
        #expect(await events.next()?.event == .slashCommandsUpdated(provider: .claude, names: [], details: merged))
        #expect(await r.state.slashCommandDetails[.claude] == merged)
    }

    @Test func aBareDetailClearsItsNamesOldTextAndIsNotKept() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        // Only bare details and nothing stored: nothing to keep, nothing published.
        await r.state.mergeSlashCommandDetails(provider: .claude, [.init(name: "a"), .init(name: "b", description: " ", argumentHint: "")])
        #expect(r.hub.lastSeq == 0)
        #expect(await r.state.slashCommandDetails.isEmpty)

        await r.state.mergeSlashCommandDetails(provider: .claude, [.init(name: "a", description: "A"), .init(name: "b", description: "B")])
        var events = r.hub.subscribe().makeAsyncIterator()
        // A later report lists "a" without text: its old description no longer holds.
        await r.state.mergeSlashCommandDetails(provider: .claude, [.init(name: "a")])
        #expect(await events.next()?.event == .slashCommandsUpdated(provider: .claude, names: [], details: [.init(name: "b", description: "B")]))
        await r.state.mergeSlashCommandDetails(provider: .claude, [.init(name: "b")])
        #expect(await events.next()?.event == .slashCommandsUpdated(provider: .claude, names: [], details: []))
        #expect(await r.state.slashCommandDetails.isEmpty)
    }

    @Test func detailsForNamesTheHostDoesNotListAreKept() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        // A project's command (an agent launch's answer) the host's probe never listed: its text still shows.
        await r.state.setSlashCommands(provider: .claude, ["compact"])
        await r.state.mergeSlashCommandDetails(provider: .claude, [.init(name: "project-only", description: "Only here")])
        #expect(await r.state.slashCommandDetails[.claude] == [.init(name: "project-only", description: "Only here")])
        #expect(await r.state.slashCommands[.claude] == ["compact"])
    }

    @Test func emptyOrHostileDetailsChangeNothing() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        await r.state.mergeSlashCommandDetails(provider: .claude, [])
        await r.state.mergeSlashCommandDetails(provider: .claude, [
            .init(name: "bad\u{202E}name", description: "spoof"), .init(name: "", description: "x"), .init(name: "/", description: "x"),
            .init(name: String(repeating: "n", count: SlashCommandList.maxNameBytes + 1), description: "long"),
        ])
        #expect(r.hub.lastSeq == 0)
        #expect(await r.state.slashCommandDetails.isEmpty)
    }

    @Test func mergedTextIsSanitized() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        await r.state.mergeSlashCommandDetails(provider: .claude, [
            .init(name: "/a", description: "  Line\none\u{202E} ", argumentHint: "\t<n>\u{200B}"),
            .init(name: "a", description: "duplicate, first wins"),
            .init(name: "b", description: String(repeating: "d", count: 1_000)),
        ])
        let stored = await r.state.slashCommandDetails[.claude]
        #expect(stored?.map(\.name) == ["a", "b"])
        #expect(stored?.first == .init(name: "a", description: "Line one", argumentHint: "<n>"))
        #expect(stored?.last?.description?.utf8.count == SlashCommandDetail.maxDescriptionBytes)
    }

    @Test func theListIsCappedKeepingTheNewest() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        let old = (0..<SlashCommandList.maxCount).map { SlashCommandDetail(name: "old\($0)", description: "o") }
        await r.state.mergeSlashCommandDetails(provider: .claude, old)
        await r.state.mergeSlashCommandDetails(provider: .claude, [.init(name: "new", description: "n")])
        let stored = try #require(await r.state.slashCommandDetails[.claude])
        #expect(stored.count == SlashCommandList.maxCount)
        #expect(stored.first == .init(name: "new", description: "n"))
        #expect(!stored.contains { $0.name == "old\(SlashCommandList.maxCount - 1)" })
    }

    @Test func eachProviderKeepsItsOwnDetails() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        await r.state.setSlashCommands(provider: .claude, ["compact"])
        await r.state.mergeSlashCommandDetails(provider: .claude, [.init(name: "compact", description: "Claude's")])
        var events = r.hub.subscribe().makeAsyncIterator()
        await r.state.mergeSlashCommandDetails(provider: .codex, [.init(name: "compact", description: "Codex's")])
        // The event carries Codex's names (none) and details only.
        #expect(await events.next()?.event == .slashCommandsUpdated(provider: .codex, names: [], details: [.init(name: "compact", description: "Codex's")]))
        #expect(await r.state.slashCommandDetails == [
            .claude: [.init(name: "compact", description: "Claude's")], .codex: [.init(name: "compact", description: "Codex's")],
        ])
    }

    @Test func providersPastTheCapAreRefused() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        for index in 0..<HostCacheStore.maxProviders {
            await r.state.mergeSlashCommandDetails(provider: ProviderID(rawValue: "p\(index)"), [.init(name: "a", description: "A")])
        }
        let seq = r.hub.lastSeq
        await r.state.mergeSlashCommandDetails(provider: "extra", [.init(name: "a", description: "A")])
        #expect(r.hub.lastSeq == seq)
        #expect(await r.state.slashCommandDetails.count == HostCacheStore.maxProviders)
        // A provider already kept still updates at the cap.
        await r.state.mergeSlashCommandDetails(provider: "p0", [.init(name: "a", description: "A2")])
        #expect(r.hub.lastSeq == seq + 1)
    }

    @Test func theSnapshotCarriesTheDetails() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        #expect(await r.state.snapshot.slashCommandDetails.isEmpty)
        await r.state.mergeSlashCommandDetails(provider: .claude, [.init(name: "a", description: "A", argumentHint: "<x>")])
        #expect(await r.state.snapshot.slashCommandDetails == [.claude: [.init(name: "a", description: "A", argumentHint: "<x>")]])
    }

    @Test func newNamesArePublishedWithTheCurrentDetails() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        await r.state.mergeSlashCommandDetails(provider: .claude, [.init(name: "compact", description: "Compact")])
        var events = r.hub.subscribe().makeAsyncIterator()
        await r.state.setSlashCommands(provider: .claude, ["compact", "review"])
        #expect(await events.next()?.event == .slashCommandsUpdated(
            provider: .claude, names: ["compact", "review"], details: [.init(name: "compact", description: "Compact")]
        ))
        // Another provider's names never carry Claude's details.
        await r.state.setSlashCommands(provider: .codex, ["x"])
        #expect(await events.next()?.event == .slashCommandsUpdated(provider: .codex, names: ["x"], details: []))
    }
}
