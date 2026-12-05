import Foundation
import SlotsClient
import Synchronization
import Testing
@testable import PercolatorCore

/// Records each `simctl delete` and answers per udid (default success).
final class SimctlRunner: CommandRunning, @unchecked Sendable {
    private let state = Mutex<[[String]]>([])
    var replies: [String: CommandResult] = [:]
    var throwing: Set<String> = []
    var defaultsOutput = CommandResult(status: 1, stdout: "", stderr: "")
    var simctlCalls: [[String]] { state.withLock { $0 } }
    /// Called while each simctl command "runs".
    var onSimctl: (@Sendable ([String]) -> Void)?

    func run(
        _ executable: URL, arguments: [String], currentDirectory: URL?, environment: [String: String]?, timeout: Duration?
    ) async throws -> CommandResult {
        if executable.lastPathComponent == "defaults" { return defaultsOutput }
        state.withLock { $0.append(arguments) }
        onSimctl?(arguments)
        if throwing.contains(arguments.last ?? "") { throw CommandTimedOut(timeout: .seconds(60)) }
        return replies[arguments.last ?? ""] ?? CommandResult(status: 0, stdout: "", stderr: "")
    }
}

@Suite(.serialized, .timeLimit(.minutes(1))) struct WorktreeArtifactCleanerTests {
    struct Rig {
        let temp: TempDir
        init() throws { temp = try TempDir() }
        var derived: URL { temp.url.appending(path: "DerivedData", directoryHint: .isDirectory) }
        var home: URL { temp.url.appending(path: "home", directoryHint: .isDirectory) }
        let registry = FakeSimRegistry()
        var worktree: String { temp.url.appending(path: "wt").path }

        func folder(_ name: String, workspace: String?, rawPlist: Data? = nil) throws {
            let dir = derived.appending(path: name, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if let rawPlist {
                try rawPlist.write(to: dir.appending(path: "info.plist"))
            } else if let workspace {
                try Self.plist(["WorkspacePath": workspace]).write(to: dir.appending(path: "info.plist"))
            }
        }

        static func plist(_ value: [String: Any]) throws -> Data {
            try PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0)
        }

        func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: derived.appending(path: name).path) }

        func cleaner(
            _ runner: SimctlRunner = SimctlRunner(), derivedData: (@Sendable () -> URL?)? = nil,
            isInUse: @escaping @Sendable (String) async -> Bool = { _ in false }, uses: SimulatorUses? = nil
        ) -> WorktreeArtifactCleaner {
            WorktreeArtifactCleaner(derivedData: derivedData, home: home, registry: registry, runner: runner, isInUse: isInUse, uses: uses)
        }
    }

    @Test func deletesOnlyDerivedDataOfTheWorktree() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.folder("match", workspace: rig.worktree + "/App.xcworkspace")
        try rig.folder("exact", workspace: rig.worktree)
        try rig.folder("sibling", workspace: rig.worktree + "2/App.xcodeproj")
        try rig.folder("other", workspace: "/elsewhere/App.xcodeproj")
        try rig.folder("noplist", workspace: nil)
        try rig.folder("corrupt", workspace: nil, rawPlist: Data("not a plist".utf8))
        try rig.folder("wrongtype", workspace: nil, rawPlist: Rig.plist(["WorkspacePath": 3]))
        let derived = rig.derived
        await rig.cleaner(derivedData: { derived }).clean(worktree: rig.worktree)
        #expect(!rig.exists("match"))
        #expect(!rig.exists("exact"))
        for kept in ["sibling", "other", "noplist", "corrupt", "wrongtype"] { #expect(rig.exists(kept), "\(kept)") }
    }

    @Test func honoursTheCustomLocationFromDefaults() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.folder("match", workspace: rig.worktree + "/A.xcodeproj")
        let runner = SimctlRunner()
        runner.defaultsOutput = CommandResult(status: 0, stdout: rig.derived.path + "\n", stderr: "")
        await rig.cleaner(runner).clean(worktree: rig.worktree)
        #expect(!rig.exists("match"))
    }

    @Test func aRelativeCustomLocationFallsBackToTheDefaultUnderHome() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let folder = rig.home.appending(path: "Library/Developer/Xcode/DerivedData/match", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Rig.plist(["WorkspacePath": rig.worktree + "/A.xcodeproj"]).write(to: folder.appending(path: "info.plist"))
        let runner = SimctlRunner()
        runner.defaultsOutput = CommandResult(status: 0, stdout: "relative/dd\n", stderr: "")
        await rig.cleaner(runner).clean(worktree: rig.worktree)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func aMissingDerivedDataFolderIsANoOp() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let derived = rig.derived
        await rig.cleaner(derivedData: { derived }).clean(worktree: rig.worktree)
        #expect(!FileManager.default.fileExists(atPath: derived.path))
    }

    @Test func cleaningAsksXcslotToDeleteTheSimulatorsInsideTheWorktree() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        rig.registry.update { $0.sims = [FakeSimRegistry.sim("IN", worktree: rig.worktree), FakeSimRegistry.sim("SIB", worktree: rig.worktree + "2")] }
        let derived = rig.derived
        await rig.cleaner(derivedData: { derived }).clean(worktree: rig.worktree)
        #expect(rig.registry.requests == [.delete(.inside(rig.worktree))])
        #expect(rig.registry.sims.map(\.udid) == ["SIB"])
    }

    @Test func aRemovedWorktreeUnderASymlinkedParentStillMatches() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        // temp.url is canonical (/private/tmp/...); the stored path may come through the /tmp symlink.
        let canonical = rig.temp.url.path
        try #require(canonical.hasPrefix("/private/tmp/"))
        let viaSymlink = "/tmp/" + canonical.dropFirst("/private/tmp/".count) + "/wt"
        try rig.folder("match", workspace: rig.worktree + "/A.xcodeproj")
        let derived = rig.derived
        await rig.cleaner(derivedData: { derived }).clean(worktree: viaSymlink)
        #expect(!rig.exists("match"))
        #expect(rig.registry.requests == [.delete(.inside(rig.worktree))], "the canonical path")
    }

    @Test func anXcslotThatCantRunLeavesTheDerivedDataCleanAlone() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        rig.registry.update { $0.unavailable = true }
        try rig.folder("match", workspace: rig.worktree + "/A.xcodeproj")
        let derived = rig.derived
        await rig.cleaner(derivedData: { derived }).clean(worktree: rig.worktree)
        #expect(!rig.exists("match"))
        #expect(await rig.cleaner().deleteExpiredSimulators(nil).isEmpty)
        #expect(await rig.cleaner().artifacts(of: [rig.worktree]).isEmpty)
    }

    // MARK: Simulator artifacts and expiry (#804, #1019, #1060)

    @Test func artifactsGoToTheDeepestCheckoutWithXcslotsStateAndExpiry() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let outer = rig.temp.url.appending(path: "outer").path, inner = outer + "/inner"
        rig.registry.update {
            $0.sims = [
                FakeSimRegistry.sim("OUTER", worktree: outer, expired: true),
                FakeSimRegistry.sim("INNER", worktree: inner + "/sub", state: "Booted"),
                FakeSimRegistry.sim("LEASED", worktree: inner, leased: true, expired: true),
                FakeSimRegistry.sim("UNPROBED", worktree: inner, leased: nil, expired: true),
                FakeSimRegistry.sim("SHOWN", worktree: inner, expired: true),
                FakeSimRegistry.sim("UNLISTED", worktree: inner, state: nil, expired: true),
                FakeSimRegistry.sim("ELSEWHERE", worktree: "/elsewhere", expired: true),
            ]
        }
        let derived = rig.derived
        let found = await rig.cleaner(derivedData: { derived }, isInUse: { $0 == "SHOWN" }).artifacts(of: [outer, inner])
        #expect(rig.registry.requests == [.list(prefix: "ptr-")])
        #expect(found[outer]?.simulators.map(\.udid) == ["OUTER"])
        #expect(found[outer]?.expiredSimulators.map(\.udid) == ["OUTER"])
        #expect(found[inner]?.simulators.map(\.udid) == ["INNER", "LEASED", "UNPROBED", "SHOWN", "UNLISTED"])
        #expect(found[inner]?.expiredSimulators.map(\.udid) == ["UNLISTED"], "leased, unprobeable and in-use ones never expire")
        let byUDID = Dictionary(uniqueKeysWithValues: (found[inner]?.simulators ?? []).map { ($0.udid, $0) })
        #expect(byUDID["INNER"]?.isShutDown == false && byUDID["LEASED"]?.isShutDown == true)
        #expect(byUDID["LEASED"]?.directory.path == "/devices/LEASED")
        #expect(byUDID["UNLISTED"]?.directory == rig.home.appending(path: "Library/Developer/CoreSimulator/Devices/UNLISTED", directoryHint: .isDirectory))
    }

    @Test func expiryAsksXcslotForTheDeletableOnesUnderTheirUseClaims() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        rig.registry.update {
            $0.sims = [
                FakeSimRegistry.sim("OLD", expired: true), FakeSimRegistry.sim("SHOWN", expired: true),
                FakeSimRegistry.sim("SHARED", expired: true), FakeSimRegistry.sim("FRESH"),
                FakeSimRegistry.sim("LEASED", leased: true, expired: true), FakeSimRegistry.sim("NOT-ASKED", expired: true),
            ]
        }
        let uses = SimulatorUses()
        let usesRoot = rig.temp.url.appending(path: "simulators", directoryHint: .isDirectory)
        uses.use(root: usesRoot)
        // Another daemon of this home shows SHARED.
        let other = try #require(try SimUseStore(root: usesRoot).share(udid: "SHARED"))
        defer { other.release() }
        // While xcslot deletes, every chosen udid is claimed: nobody may share it.
        let claimed = Mutex<[String: Bool]>([:])
        rig.registry.update { state in
            state.onRequest = { request in
                guard case .expire = request else { return }
                for udid in ["OLD", "SHOWN"] {
                    claimed.withLock { $0[udid] = (try? SimUseStore(root: usesRoot).share(udid: udid)) == nil }
                }
            }
        }
        let cleaner = rig.cleaner(isInUse: { $0 == "SHOWN" }, uses: uses)
        let gone = await cleaner.deleteExpiredSimulators(["OLD", "SHOWN", "SHARED", "FRESH", "LEASED"])
        #expect(gone == ["OLD"])
        #expect(rig.registry.requests.last == .expire(prefix: "ptr-", delete: .udids(["OLD"]), shutdown: []))
        #expect(claimed.withLock { $0["OLD"] } == true, "claimed across the call")
        #expect(try SimUseStore(root: usesRoot).claim(udid: "OLD") != nil, "and released after it")
        // Nothing deletable: no expire at all.
        let before = rig.registry.requests.count
        #expect(await cleaner.deleteExpiredSimulators(["FRESH"]).isEmpty)
        #expect(rig.registry.requests.count == before + 1, "the list only")
    }

    /// One claim, in-use check and `expire` per device: a session that starts using one while another is deleted keeps it.
    @Test func aSimulatorTakenUpWhileAnotherIsDeletedIsKept() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let inUse = Mutex<Set<String>>([])
        let uses = SimulatorUses()
        let usesRoot = rig.temp.url.appending(path: "simulators", directoryHint: .isDirectory)
        uses.use(root: usesRoot)
        rig.registry.update { state in
            state.sims = [FakeSimRegistry.sim("A", expired: true), FakeSimRegistry.sim("C", expired: true)]
            state.onRequest = { request in
                guard case .expire(_, .udids(let udids), _) = request, udids.contains("A") else { return }
                inUse.withLock { _ = $0.insert("C") }
                // A tab opens on A while it is claimed: refused now, taken once the claim goes.
                uses.set(["A"], from: .tabs)
            }
        }
        let cleaner = rig.cleaner(isInUse: { udid in inUse.withLock { $0.contains(udid) } }, uses: uses)
        #expect(await cleaner.deleteExpiredSimulators(nil) == ["A"])
        #expect(rig.registry.requests.last == .expire(prefix: "ptr-", delete: .udids(["A"]), shutdown: []))
        await uses.settled()
        #expect(try SimUseStore(root: usesRoot).claim(udid: "A") == nil, "the refused use is taken when the claim goes")
    }

    @Test func xcslotsRefusalsAndFailuresAreNotGone() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        rig.registry.update {
            $0.sims = [FakeSimRegistry.sim("FAILS", expired: true), FakeSimRegistry.sim("OK", expired: true)]
            $0.failing = ["FAILS"]
        }
        #expect(await rig.cleaner().deleteExpiredSimulators(nil) == ["OK"])
        rig.registry.update { $0.unlisted = true }
        #expect(await rig.cleaner().deleteExpiredSimulators(nil).isEmpty, "no device list: nothing is expired")
    }

    @Test func aFolderThatCantBeDeletedIsSkippedAndTheRestStillGo() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.folder("a-stuck", workspace: rig.worktree + "/A.xcodeproj")
        try rig.folder("b-fine", workspace: rig.worktree + "/B.xcodeproj")
        let stuck = rig.derived.appending(path: "a-stuck/locked", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: stuck, withIntermediateDirectories: true)
        try "x".write(to: stuck.appending(path: "file"), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: stuck.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stuck.path) }
        let derived = rig.derived
        await rig.cleaner(derivedData: { derived }).clean(worktree: rig.worktree)
        #expect(rig.exists("a-stuck"))
        #expect(!rig.exists("b-fine"))
    }

    @Test func hostileWorkspacePathsLeaveFoldersAlone() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.folder("empty", workspace: "")
        try rig.folder("root", workspace: "/")
        try rig.folder("dotdot", workspace: rig.worktree + "/../x")
        try rig.folder("relative", workspace: "wt/A.xcodeproj")
        let derived = rig.derived
        await rig.cleaner(derivedData: { derived }).clean(worktree: rig.worktree)
        for name in ["empty", "root", "dotdot", "relative"] { #expect(rig.exists(name), "\(name)") }
    }

    // MARK: Ownerless sweep (#802)

    @Test func ownerlessSweepDeletesDerivedDataOfGonePathsInsideARootOnly() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let root = rig.temp.url.appending(path: "root", directoryHint: .isDirectory)
        let live = root.appending(path: "live", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: live, withIntermediateDirectories: true)
        try rig.folder("dead-inside", workspace: root.path + "/gone/App.xcodeproj")
        try rig.folder("dead-root-itself", workspace: root.path + "/App.xcworkspace")
        try rig.folder("live-inside", workspace: live.path)
        try rig.folder("dead-outside", workspace: rig.temp.url.path + "/elsewhere/App.xcodeproj")
        try rig.folder("dead-sibling", workspace: root.path + "2/App.xcodeproj")
        try rig.folder("escapes-root", workspace: root.path + "/../elsewhere/App.xcodeproj")
        try rig.folder("unmounted-root", workspace: rig.temp.url.path + "/missing-root/gone/App.xcodeproj")
        try rig.folder("noplist", workspace: nil)
        try rig.folder("corrupt", workspace: nil, rawPlist: Data("not a plist".utf8))
        try rig.folder("relative", workspace: "root/gone/App.xcodeproj")
        let derived = rig.derived
        let roots = [root.path, rig.temp.url.path + "/missing-root"]
        await rig.cleaner(derivedData: { derived }).sweepOwnerless(roots: roots)
        #expect(!rig.exists("dead-inside"))
        #expect(!rig.exists("dead-root-itself"))
        for kept in ["live-inside", "dead-outside", "dead-sibling", "escapes-root", "unmounted-root", "noplist", "corrupt", "relative"] {
            #expect(rig.exists(kept), "\(kept)")
        }
    }

    @Test func ownerlessSweepKeepsDerivedDataOfALiveCheckoutMissingOnlyItsProject() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let fm = FileManager.default
        let root = rig.temp.url.appending(path: "root", directoryHint: .isDirectory)
        // A pool slot on a branch without the project, a generated project after `git clean -fdx`: `.git` is a file in a
        // linked worktree, a folder in a clone.
        let slot = root.appending(path: "wt-01", directoryHint: .isDirectory)
        try fm.createDirectory(at: slot.appending(path: "sub"), withIntermediateDirectories: true)
        try Data("gitdir: /x".utf8).write(to: slot.appending(path: ".git"))
        let clone = root.appending(path: "clone", directoryHint: .isDirectory)
        try fm.createDirectory(at: clone.appending(path: ".git"), withIntermediateDirectories: true)
        try rig.folder("slot-project", workspace: slot.path + "/App.xcodeproj")
        try rig.folder("slot-nested", workspace: slot.path + "/sub/gen/App.xcodeproj")
        try rig.folder("clone-project", workspace: clone.path + "/App.xcworkspace")
        // Can't look (no permission): unknown, never gone.
        let locked = root.appending(path: "locked", directoryHint: .isDirectory)
        try fm.createDirectory(at: locked, withIntermediateDirectories: true)
        try rig.folder("unreadable", workspace: locked.path + "/wt/App.xcodeproj")
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        try rig.folder("gone", workspace: root.path + "/wt-02/App.xcodeproj")
        let derived = rig.derived
        await rig.cleaner(derivedData: { derived }).sweepOwnerless(roots: [root.path])
        for kept in ["slot-project", "slot-nested", "clone-project", "unreadable"] { #expect(rig.exists(kept), "\(kept)") }
        #expect(!rig.exists("gone"))
    }

    @Test func ownerlessSweepMatchesRootsThroughSymlinks() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let canonical = rig.temp.url.path
        try #require(canonical.hasPrefix("/private/tmp/"))
        let root = rig.temp.url.appending(path: "root", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let viaSymlink = "/tmp/" + canonical.dropFirst("/private/tmp/".count) + "/root"
        try rig.folder("dead", workspace: viaSymlink + "/gone/App.xcodeproj")
        let derived = rig.derived
        await rig.cleaner(derivedData: { derived }).sweepOwnerless(roots: [root.path])
        #expect(!rig.exists("dead"))
    }

    @Test func ownerlessSweepAsksXcslotToDeleteTheGoneWorktreesSimulators() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        rig.registry.update { $0.sims = [FakeSimRegistry.sim("GONE", gone: true), FakeSimRegistry.sim("LIVE")] }
        let derived = rig.derived
        await rig.cleaner(derivedData: { derived }).sweepOwnerless(roots: [])
        #expect(rig.registry.requests == [.delete(.gone), .deleteGoneDerivedData])
        #expect(rig.registry.sims.map(\.udid) == ["LIVE"])
    }

    /// Checkouts outside Percolator's roots (#1221): xcslot reclaims the DerivedData its builds recorded; a failure is
    /// only logged and the sweep goes on.
    @Test func ownerlessSweepAsksXcslotForTheDerivedDataOfGoneCheckouts() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        rig.registry.update { $0.derivedDataReply = SlotsDerivedDataChanges(deleted: ["/dd/A"], failed: [.init(folder: "/dd/B", message: "m")]) }
        let derived = rig.derived
        let cleaner = rig.cleaner(derivedData: { derived })
        await cleaner.sweepOwnerless(roots: [])
        #expect(rig.registry.requests.contains(.deleteGoneDerivedData))
        rig.registry.update { $0.unavailable = true }
        await cleaner.sweepOwnerless(roots: [])
        #expect(rig.registry.requests.filter { $0 == .deleteGoneDerivedData }.count == 2)
    }

    @Test func pathComponentPrefix() {
        #expect(WorktreeArtifactCleaner.path("/a/wt/x", isInside: "/a/wt", caseInsensitive: false))
        #expect(!WorktreeArtifactCleaner.path("/a/wt2", isInside: "/a/wt", caseInsensitive: false))
        #expect(WorktreeArtifactCleaner.path("/A/WT", isInside: "/a/wt", caseInsensitive: true))
        #expect(!WorktreeArtifactCleaner.path("/A/WT", isInside: "/a/wt", caseInsensitive: false))
    }
}
