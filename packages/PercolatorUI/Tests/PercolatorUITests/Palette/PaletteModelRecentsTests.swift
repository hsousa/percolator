import PercolatorClient
import Testing
@testable import PercolatorUI

/// The empty state's Recent section and the `setHostScope` effect (#865).
@MainActor @Suite(.timeLimit(.minutes(1))) struct PaletteModelRecentsTests {
    static let commands = PaletteModelTests.commands
    static let sessions = PaletteModelTests.sessions
    static let context = PaletteModelTests.context

    let log = PaletteLog()

    func item(_ id: String, _ title: String, in section: PaletteSection = commands, effect: PaletteEffect? = nil) -> PaletteItem {
        let log = log
        let action = effect.map { PaletteAction(id: "go", title: "Go", effect: $0) }
            ?? PaletteAction(id: "open", title: "Open") { log.entries.append("open \(id)") }
        return PaletteItem(id: id, title: title, section: section.id, actions: [action])
    }

    func stub() -> StubPalettePlugin {
        StubPalettePlugin(sections: [Self.commands, Self.sessions])
    }

    @Test func recentPicksShowFirstInTheEmptyStateAndNowhereElse() {
        let stub = stub()
        stub.instant = [item("c", "Show Diff"), item("s1", "Fix login", in: Self.sessions), item("s2", "Docs", in: Self.sessions)]
        stub.empty = [item("c", "Show Diff"), item("s2", "Docs", in: Self.sessions)]
        let model = PaletteModel(plugins: [stub], context: Self.context, recents: ["s2", "s1"])
        #expect(model.sections.map(\.section.id) == [PaletteSection.recent.id, "commands"])
        #expect(model.sections.first?.rows.map(\.id) == ["s2", "s1"])
        #expect(model.selectedID == "s2")
    }

    @Test func aRecentIDNoPluginOffersAnyMoreIsLeftOut() {
        let stub = stub()
        stub.instant = [item("c", "Show Diff")]
        let model = PaletteModel(plugins: [stub], context: Self.context, recents: ["gone", "c"])
        #expect(model.sections.first?.rows.map(\.id) == ["c"])
    }

    @Test func theRecentSectionIsCut() {
        let stub = stub()
        stub.instant = (0 ..< 9).map { item("i\($0)", "Item \($0)") }
        let model = PaletteModel(plugins: [stub], context: Self.context, recents: (0 ..< 9).map { "i\($0)" })
        #expect(model.sections.first?.rows.count == PaletteModel.maxRecentRows)
    }

    @Test func typingOrAScopeHidesTheRecentSection() {
        let stub = stub()
        stub.scopes = [PaletteScope(id: "sessions", title: "Sessions", sections: ["sessions"])]
        stub.instant = [item("s1", "Fix login", in: Self.sessions)]
        let model = PaletteModel(plugins: [stub], context: Self.context, recents: ["s1"])
        model.query = "fix"
        #expect(model.sections.map(\.section.id) == ["sessions"])
        model.query = ""
        #expect(model.handle(.tab))
        #expect(model.sections.map(\.section.id) == ["sessions"])
    }

    @Test func aSetHostScopeActionScopesTheHostsAndKeepsThePaletteOpen() {
        let stub = stub()
        stub.instant = [item("h", "Studio", effect: .setHostScope(.host(PaletteModelTests.studio)))]
        let model = PaletteModel(plugins: [stub], context: Self.context)
        model.onClose = { [log] in log.entries.append("close") }
        model.onUsed = { [log] in log.entries.append("used \($0)") }
        model.query = "studio"
        model.handle(.enter)
        #expect(model.hostScope == .host(PaletteModelTests.studio))
        #expect(model.query.isEmpty)
        #expect(log.entries == ["used h"])
    }

    @Test func aSetHostScopeToAnUnknownHostDoesNothing() {
        let stub = stub()
        stub.instant = [item("h", "Gone", effect: .setHostScope(.host(.remote("gone"))))]
        let model = PaletteModel(plugins: [stub], context: Self.context)
        model.query = "gone"
        model.handle(.enter)
        #expect(model.hostScope == .host(.local))
        #expect(model.query == "gone")
    }

    @Test func theRecentSectionTakesThePluginsRecentItems() {
        final class Narrow: PalettePlugin {
            let id = "narrow"
            let sections = [PaletteModelRecentsTests.commands]
            func items(in context: PaletteContext) -> [PaletteItem] {
                ["a", "b"].map { PaletteItem(id: $0, title: $0, section: "commands", actions: []) }
            }
            func recentItems(in context: PaletteContext) -> [PaletteItem] { items(in: context).filter { $0.id == "b" } }
        }
        let model = PaletteModel(plugins: [Narrow()], context: Self.context, recents: ["a", "b"])
        #expect(model.sections.first?.section.id == PaletteSection.recent.id)
        #expect(model.sections.first?.rows.map(\.id) == ["b"])
    }

    @Test func onlyPluginsWithAnAsyncSectionAreAsked() async {
        let clock = ManualClock()
        let instant = StubPalettePlugin(id: "instant", sections: [Self.commands])
        let async = StubPalettePlugin(id: "async", sections: [PaletteModelTests.transcripts])
        let model = PaletteModel(plugins: [instant, async], context: Self.context, clock: clock, debounce: .milliseconds(150))
        model.query = "x"
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(150))
        #expect(await waitFor { !model.isSearching })
        #expect(instant.asked.isEmpty)
        #expect(async.asked == ["x@local"])
    }
}
