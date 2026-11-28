import Foundation
@testable import PercolatorCore
import PercolatorProtocol
import Slots
import SlotsClient
import Testing

/// ADR 0030: each Percolator home has its own xcslot store and private simulator names.
@Suite(.timeLimit(.minutes(1))) struct XcslotHomeTests {
    @Test func theHomesStoreAndPrefixReplaceInheritedOnes() {
        let home = URL(fileURLWithPath: "/h/.percolator/xcslot", isDirectory: true)
        // As from a daemon started in another home's terminal.
        let inherited = ["PATH": "/bin", "XCSLOT_HOME": "/other/xcslot", "XCSLOT_SIM_PREFIX": "ptr-"]
        #expect(XcslotHome.applying(to: inherited, home: home, debug: true)
            == ["PATH": "/bin", "XCSLOT_HOME": "/h/.percolator/xcslot", "XCSLOT_SIM_PREFIX": "ptr-dev-"])
        #expect(XcslotHome.applying(to: [:], home: home, debug: false)
            == ["XCSLOT_HOME": "/h/.percolator/xcslot", "XCSLOT_SIM_PREFIX": "ptr-"])
    }

    /// A daemon on a scripted simctl (UI tests, `Daemon(simctl:)`) never lets xcslot reach the host's simulators.
    @Test func aScriptedSimctlGivesXcslotNoXcrun() {
        let inherited = ["PATH": "/bin"]
        let scripted = XcslotHome.simRegistry(environment: inherited, scriptedSimctl: true)
        let xcrun = scripted["XCSLOT_XCRUN"]
        #expect(xcrun != nil && !FileManager.default.isExecutableFile(atPath: xcrun ?? ""))
        #expect(scripted["PATH"] == "/bin")
        #expect(XcslotHome.simRegistry(environment: inherited, scriptedSimctl: false) == inherited)
        let fake = ["XCSLOT_XCRUN": "/t/fake-xcrun"]
        #expect(XcslotHome.simRegistry(environment: fake, scriptedSimctl: true) == fake, "a test's own fake xcrun stays")
    }

    @Test func theStoreRootIsUnderTheHome() {
        let home = URL(fileURLWithPath: "/h/.percolator-dev/xcslot", isDirectory: true)
        #expect(SlotStore.defaultRoot(environment: XcslotHome.applying(to: [:], home: home)).path == "/h/.percolator-dev/xcslot/v1")
        #expect(PercolatorPaths(root: URL(fileURLWithPath: "/h/.percolator-dev", isDirectory: true)).xcslotHome.path
            == "/h/.percolator-dev/xcslot")
    }

    /// Release keeps the names it gave before ADR 0030; Debug gets its own, so the two never share a simulator.
    @Test func releaseKeepsPtrAndDebugGetsItsOwn() {
        #expect(XcslotHome.simPrefix(debug: false) == "ptr-")
        #expect(XcslotHome.simPrefix(debug: true) == "ptr-dev-")
        // Expiry's "private" test covers both and the imported Release names.
        for prefix in [XcslotHome.simPrefix(debug: false), XcslotHome.simPrefix(debug: true)] {
            #expect(SimulatorExpiry.isPrivate("\(prefix)a-iPhone 17"))
        }
    }
}

/// The one-time cut-over import of the old shared store's `sims.json` (ADR 0030), through `xcslot sim import` (in
/// process, #1060) into the home's store (`XCSLOT_HOME` = `home/xcslot`).
@Suite(.timeLimit(.minutes(1))) struct XcslotSimImportTests {
    let temp: TempDir
    let old: URL
    let new: URL
    let marker: URL
    static let start = Date(timeIntervalSince1970: 1_800_000_000)

    init() throws {
        temp = try TempDir()
        old = temp.url.appending(path: "old/v1", directoryHint: .isDirectory)
        new = temp.url.appending(path: "home/xcslot/v1", directoryHint: .isDirectory)
        marker = temp.url.appending(path: "home/xcslot/sims-imported")
    }

    func entry(_ udid: String, _ worktree: String) -> SimRegistry.Entry {
        SimRegistry.Entry(udid: udid, worktree: worktree, registeredAt: Self.start, name: "ptr-\(udid)", lastUsed: Self.start)
    }

    func seedOld(_ entries: [SimRegistry.Entry]) throws {
        try SimRegistry(root: old).importing(entries)
    }

    var registry: InProcessSimRegistry {
        let home = new.deletingLastPathComponent().path
        return InProcessSimRegistry(environment: { ["XCSLOT_HOME": home] })
    }

    func run(_ roots: [String] = ["/p/app", "/h/worktrees"], from source: URL? = nil, marker: URL? = nil) async -> Int? {
        await XcslotSimImport.run(from: source ?? old, into: registry, marker: marker ?? self.marker, roots: roots)
    }

    @Test func importsOnlyThisHomesCheckoutsAndLeavesTheOldStoreAlone() async throws {
        try seedOld([
            entry("ROOT", "/p/app"), entry("INSIDE", "/p/app/sub"), entry("POOL", "/h/worktrees/app/wt-01"),
            entry("NEIGHBOUR", "/p/app2"), entry("OTHER", "/elsewhere/wt-1"), entry("EMPTY", ""),
        ])
        let before = try Data(contentsOf: old.appending(path: "sims.json"))
        #expect(await run() == 3)
        #expect(try SimRegistry(root: new).entries() == [
            entry("ROOT", "/p/app"), entry("INSIDE", "/p/app/sub"), entry("POOL", "/h/worktrees/app/wt-01"),
        ])
        #expect(try Data(contentsOf: old.appending(path: "sims.json")) == before)
        #expect(FileManager.default.fileExists(atPath: marker.path))
    }

    /// In process as through the CLI: `--inside`/`--worktree` paths are realpath'd (a session root under /var or a link
    /// still matches what xcslot registered).
    @Test func theInProcessRegistryResolvesPathsAsTheCLIDoes() async throws {
        let real = temp.url.appending(path: "real/wt", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        let link = temp.url.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real.deletingLastPathComponent())
        try SimRegistry(root: new).importing([entry("A", SimAPI.canonical(real.path))])
        let listed = await registry.list(inside: link.appending(path: "wt").path, registryOnly: true)
        #expect(listed?.sims.map(\.udid) == ["A"])
    }

    /// Once: an entry the old store gains later (its running jobs finish there) never moves; nothing is duplicated.
    @Test func runsOnceAndIsIdempotent() async throws {
        try seedOld([entry("A", "/p/app")])
        #expect(await run() == 1)
        try seedOld([entry("LATER", "/p/app")])
        #expect(await run() == nil)
        #expect(try SimRegistry(root: new).entries().map(\.udid) == ["A"])
        // A marker lost after a successful import: the import again adds nothing twice.
        try FileManager.default.removeItem(at: marker)
        #expect(await run() == 1)
        #expect(try SimRegistry(root: new).entries().map(\.udid) == ["A", "LATER"])
    }

    @Test func aMissingOrCorruptOldStoreImportsNothingOnce() async throws {
        #expect(await run() == 0)
        #expect(FileManager.default.fileExists(atPath: marker.path))
        #expect(!FileManager.default.fileExists(atPath: old.path), "the old store is never created")
        try FileManager.default.removeItem(at: marker)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try Data("{not json".utf8).write(to: old.appending(path: "sims.json"))
        #expect(await run() == 0)
        #expect(try SimRegistry(root: new).entries().isEmpty)
    }

    /// A store that is the old one (`XCSLOT_HOME` already pointed at this home) imports nothing into itself.
    @Test func theSameStoreIsNotImported() async throws {
        try SimRegistry(root: new).importing([entry("A", "/p/app")])
        #expect(await run(["/"], from: new) == 0)
        #expect(try SimRegistry(root: new).entries().map(\.udid) == ["A"])
    }

    /// An unwritable marker: the import still lands, and the next start's adds nothing twice.
    @Test func anUnwritableMarkerStillImportsOnce() async throws {
        try seedOld([entry("A", "/p/app")])
        let blocked = temp.url.appending(path: "blocked")
        try Data().write(to: blocked)
        let marker = blocked.appending(path: XcslotSimImport.markerName)
        #expect(await run(["/p/app"], marker: marker) == 1)
        #expect(await run(["/p/app"], marker: marker) == 0)
        #expect(try SimRegistry(root: new).entries().map(\.udid) == ["A"])
    }

    /// The source is the store the daemon's own env names, unless that is a Percolator home's (a daemon started from
    /// another home's terminal): then the shared default, where every home's entries were.
    @Test func theSourceIsNeverAnotherHomesStore() throws {
        let plain = temp.url.appending(path: "plain", directoryHint: .isDirectory)
        #expect(XcslotSimImport.source(environment: ["XCSLOT_HOME": plain.path]) == plain.appending(path: "v1", directoryHint: .isDirectory))
        #expect(XcslotSimImport.source(environment: [:]) == SlotStore.defaultRoot(environment: [:]))
        for mark in ["shims", "sims-imported"] {
            let home = temp.url.appending(path: "\(mark)-home/xcslot", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: home.appending(path: mark), withIntermediateDirectories: true)
            #expect(XcslotSimImport.source(environment: ["XCSLOT_HOME": home.path]) == SlotStore.defaultRoot(environment: [:]))
        }
    }

    /// One owner per entry: the shared store held both homes' entries, and a simulator in two stores is expired or shut
    /// down by one while the other uses it. Release takes its projects and sessions; Debug only its own worktrees.
    @Test func debugAndReleaseNeverImportTheSameCheckout() throws {
        let project = Project(id: ProjectID(host: HostID(rawValue: "local")), name: "app", path: temp.url.path, isGitRepository: true)
        func session(_ workspace: Workspace, archived: Bool = false) -> Session {
            Session(id: SessionID(host: HostID(rawValue: "local")), projectID: project.id, name: "s", workspace: workspace,
                    status: archived ? .archived : .idle, agents: [], createdAt: Date(), lastActivityAt: Date())
        }
        let worktree = temp.url.appending(path: "wt/one").path
        let gone = temp.url.appending(path: "wt/archived").path
        let sessions = [
            session(.root), session(.worktree(path: worktree, branch: "b", baseRef: nil, owned: true)),
            session(.worktree(path: gone, branch: "c", baseRef: nil, owned: true), archived: true),
        ]
        let home = temp.url.appending(path: "home", directoryHint: .isDirectory)
        let release = XcslotSimImport.roots(sessions: sessions, projects: [project], home: home, debug: false)
        let debug = XcslotSimImport.roots(sessions: sessions, projects: [project], home: home, debug: true)
        let canonical = { (path: String) in URL(fileURLWithPath: path).canonicalized.path }
        // Archived checkouts too: the ownerless sweep then deletes their simulators.
        #expect(Set(release) == Set([canonical(temp.url.path), canonical(worktree), canonical(gone), canonical(home.path)]))
        #expect(Set(debug) == Set([canonical(worktree), canonical(gone), canonical(home.path)]))
        #expect(!debug.contains(canonical(temp.url.path)))
    }

    /// No marker when the new registry can't be written: the next start tries again.
    @Test func aFailedWriteLeavesNoMarker() async throws {
        // (xcslot answers a `registry` error document.)
        try seedOld([entry("A", "/p/app")])
        try FileManager.default.createDirectory(at: new.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: new)
        #expect(await run() == nil)
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }
}

/// Through the daemon: launches and the cut-over import (ADR 0030).
@Suite(.timeLimit(.minutes(1))) struct XcslotHomeDaemonTests {
    @Test func launchesRunInTheHomesStoreAndTheImportRunsOnceStarted() async throws {
        let setup = try AgentDaemon()
        defer { setup.temp.remove() }
        // The store this daemon used to share (its own environment's), holding a pool slot's simulator and a stranger's.
        let shared = setup.temp.url.appending(path: "shared", directoryHint: .isDirectory)
        let slotFolder = setup.paths.root.appending(path: "worktrees/app/wt-01", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: slotFolder, withIntermediateDirectories: true)
        let slot = slotFolder.canonicalized.path
        try SimRegistry(root: shared.appending(path: "v1")).importing([
            SimRegistry.Entry(udid: "SLOT", worktree: slot, registeredAt: Date(timeIntervalSince1970: 0), name: "ptr-app-wt-01-iPhone 17"),
            SimRegistry.Entry(udid: "STRANGER", worktree: "/elsewhere/wt", registeredAt: Date(timeIntervalSince1970: 0)),
        ])
        let home = setup.temp.url.path
        let daemon = try await Daemon(
            paths: setup.paths, version: "test",
            environment: { ["PATH": "/usr/bin:/bin", "HOME": home, "XCSLOT_HOME": shared.path, "XCSLOT_SIM_PREFIX": "ptr-"] },
            terminalShell: nil, registry: ProcessGroupRegistry(), catalogProbe: true
        )
        try await daemon.start()
        defer { await daemon.stop() }
        // In the background: `start` never waits on the environment (`DaemonProviderWireTests`).
        let marker = setup.paths.xcslotHome.appending(path: "sims-imported").path
        #expect(await waitFor { FileManager.default.fileExists(atPath: marker) })
        let mine = SimRegistry(root: setup.paths.xcslotHome.appending(path: "v1"))
        #expect(try mine.entries().map(\.udid) == ["SLOT"])
        #expect(try SimRegistry(root: shared.appending(path: "v1")).entries().count == 2)
        #expect(await waitFor { !setup.fake.launchStores().isEmpty })
        #expect(Set(setup.fake.launchStores()) == ["\(setup.paths.xcslotHome.path)|ptr-dev-"])
    }
}

extension XcslotHomeDaemonTests {
    /// An environment that never answers: `stop` cancels the import, which then imports nothing (its default store is
    /// not where this daemon was).
    @Test func aStoppedDaemonsImportWritesNothing() async throws {
        let setup = try AgentDaemon()
        defer { setup.temp.remove() }
        let daemon = try await Daemon(
            paths: setup.paths, version: "test",
            environment: {
                try? await Task.sleep(for: .seconds(3600))
                return [:]
            },
            knownEnvironment: { KnownEnvironment(environment: ["PATH": "/nonexistent-bin"], isCurrent: false) },
            terminalShell: nil, registry: ProcessGroupRegistry()
        )
        try await daemon.start()
        await daemon.stop()
        #expect(!FileManager.default.fileExists(atPath: setup.paths.xcslotHome.appending(path: "sims-imported").path))
        #expect(!FileManager.default.fileExists(atPath: setup.paths.xcslotHome.appending(path: "v1").path))
    }
}
