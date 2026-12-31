import Foundation
import PercolatorProtocol
import PercolatorStore
import Synchronization
import Testing
@testable import PercolatorCore

extension RealBrowserHostTests {
    /// #1666: the daemon's service over the real host: a hidden tab sleeps (its page and picture gone from the host), and
    /// wakes on its address with Back and Forward; typed text keeps it awake.
    @Test func aHiddenTabSleepsAndWakesWithItsHistory() async throws {
        try await withHost { host in
            let temp = try TempDir()
            defer { temp.remove() }
            let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
            try paths.createDirectories()
            let hub = EventHub(), store = StateStore(paths: paths, hub: hub), clock = ManualClock()
            let id = HostID(rawValue: "real")
            let project = Project(id: ProjectID(host: id, local: "p"), name: "p", path: temp.url.path, isGitRepository: false)
            _ = try await store.addProject(at: project.path) { project }
            let session = Session(
                id: SessionID(host: id, local: "s"), projectID: project.id, name: "s", workspace: .root, status: .idle,
                agents: [], createdAt: Date(timeIntervalSince1970: 1), lastActivityAt: Date(timeIntervalSince1970: 1))
            try await store.insert(session)
            // The test pages are on loopback: only memory pressure puts those to sleep.
            let memory = BrowserServiceSleepTests.Memory()
            memory.state.withLock { $0.pressure = true }
            let service = BrowserService(
                store: store, hub: hub, client: host.client, clock: clock,
                sleeping: .init(isOn: { true }, memoryBudget: { nil }, memory: memory, history: BrowserHistoryStore(database: try testDatabase(in: paths.root))))
            await service.start()
            let first = host.url("/index.html"), second = host.url("/agent.html"), third = host.url("/popup.html")
            let tab = try await store.openBrowserTab(url: first, region: .side, in: session.id, newID: BrowserTabID(host: id, local: "z"))
            func now() async -> BrowserTab? { await store.session(containingBrowserTab: tab)?.browserTabs?.first { $0.id == tab } }
            func shows(_ url: String) async throws {
                try await host.waitUntil("\(url) loaded") { let tab = await now(); return tab?.url == url && tab?.loading == false && tab?.asleep == nil }
            }
            func show() async throws { _ = try await service.geometry(BrowserGeometryParams(tabID: tab, w: 800, h: 600)) }
            func sleepPass() async {
                clock.advance(by: .seconds(61))
                await service.scheduleSleepPass().value
            }

            try await show()
            try await shows(first)
            for url in [second, third] {
                try await service.navigate(BrowserNavigateParams(tabID: tab, url: url), origin: .person)
                try await shows(url)
            }
            try await service.back(BrowserTabTarget(tabID: tab), origin: .person)
            try await shows(second)

            await sleepPass()
            #expect(await now()?.asleep == true)
            #expect(await host.client.tabs.isEmpty)
            let sleeping = await now()
            #expect(sleeping?.canGoBack == true && sleeping?.canGoForward == true)
            let picture = try #require(try await service.sleepPicture(tab))
            #expect(picture.prefix(2) == Data([0xFF, 0xD8]), "a JPEG")

            try await show()
            try await shows(second)
            #expect(try await service.sleepPicture(tab) == nil)
            try await service.back(BrowserTabTarget(tabID: tab), origin: .person)
            try await shows(first)
            for url in [second, third] {
                try await service.forward(BrowserTabTarget(tabID: tab), origin: .person)
                try await shows(url)
            }

            // Text the person typed holds the tab; the page's own values don't.
            let form = host.url("/sleep.html")
            try await service.navigate(BrowserNavigateParams(tabID: tab, url: form), origin: .person)
            try await shows(form)
            await sleepPass()
            #expect(await now()?.asleep == true, "nothing typed yet")
            try await show()
            try await shows(form)
            func input(_ input: BrowserHostInput) async throws { try await service.input(BrowserInputParams(tabID: tab, args: input.args())) }
            try await input(.focus(true))
            try await input(.mouse(.init(phase: .down, x: 40, y: 30)))
            try await input(.mouse(.init(phase: .up, x: 40, y: 30)))
            try await host.waitUntil("the field is focused") {
                try await host.evaluate(tab.local, "document.activeElement.tagName") as? String == "INPUT"
            }
            try await input(.text(.init(calls: #"[{"op":"insert","s":"hello","r":[-1,0]}]"#)))
            await sleepPass()
            #expect(await now()?.asleep == nil)

            // Awake, it goes to the background (#1667); shown again, it is the page it was.
            func inBackground() async throws -> Bool {
                try await host.client.send(BrowserHostRequest(op: "stats")).result?["pages_background"] == "1"
            }
            clock.advance(by: .seconds(61))
            try await host.waitUntil("the page is in the background") {
                await service.backgroundPass()
                return try await inBackground()
            }
            try await show()
            #expect(try await !inBackground())
            try await host.waitUntil("the page knows it is shown") {
                try await host.evaluate(tab.local, "document.visibilityState") as? String == "visible"
            }
            await service.stop()
        }
    }
}
