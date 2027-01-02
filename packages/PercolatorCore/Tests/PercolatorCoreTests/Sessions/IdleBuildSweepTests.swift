import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// Build output of idle sessions' worktrees, second builds and the limit (ADR 0080).
@Suite(.timeLimit(.minutes(1))) struct IdleBuildSweepTests {
    private static let hour: TimeInterval = 3600

    /// `DiskRig` whose repo ignores `.build/` and `.env`, its held session last active `idleHours` ago.
    private func rig(idleHours: Double) async throws -> DiskRig {
        let r = try await DiskRig.make()
        try GitFixture.write(".build/\n.env\nresults/\n", to: ".git/info/exclude", in: r.f.repo)
        try await idle(r, hours: idleHours)
        return r
    }

    private func idle(_ r: DiskRig, hours: Double) async throws {
        try await r.f.store.updateSession(r.heldSession.id) {
            $0.lastActivityAt = ManagerFixture.now.addingTimeInterval(-hours * Self.hour)
        }
    }

    /// Dates a folder and everything directly in it.
    private func age(_ folder: String, hours: Double) throws {
        let date = ManagerFixture.now.addingTimeInterval(-hours * Self.hour)
        for name in try FileManager.default.contentsOfDirectory(atPath: folder) {
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: folder + "/" + name)
        }
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: folder)
    }

    /// A SwiftPM scratch folder with a dependency's clone in it.
    @discardableResult
    private func scratch(_ r: DiskRig, _ relative: String, in checkout: String, hours: Double = 48, blob: Bool = true) throws -> String {
        let folder = checkout + "/" + relative
        try r.write(10, at: folder + "/workspace-state.json")
        if blob { try r.write(1000, at: folder + "/out/blob") }
        try r.write(10, at: folder + "/checkouts/Dep/.git/HEAD")
        try age(folder, hours: hours)
        return folder
    }

    private func setConfig(_ r: DiskRig, _ disk: String) throws {
        let config = try String(contentsOf: r.f.paths.configFile, encoding: .utf8)
        let current = try #require(config.range(of: #"\{"lowSpace": 0[^}]*\}"#, options: .regularExpression))
        try config.replacingCharacters(in: current, with: disk).write(to: r.f.paths.configFile, atomically: true, encoding: .utf8)
    }

    @Test func anIdleSessionsBuildsGoAndEverythingElseStays() async throws {
        let r = try await rig(idleHours: 25)
        defer { r.f.temp.remove() }
        let package = try scratch(r, "packages/App/.build", in: r.held)
        let vm = r.held + "/.build/xcslot-vm/DerivedData"
        try r.write(1000, at: vm + "/Build/blob")
        try age(vm, hours: 48)
        let notes = try r.write(10, at: r.held + "/.build/bench/raw.txt")
        let derived = try r.derivedData("App-held", for: r.held, bytes: 1000)
        try age(derived, hours: 48)
        let kept = [
            notes, try r.write(10, at: r.held + "/.env"), try r.write(10, at: r.held + "/Sources/new.swift"),
            try r.result("recent", in: r.held, daysAgo: 1),
        ]
        let rootBuild = try scratch(r, ".build", in: r.root)
        let rootDerived = try r.derivedData("App-root", for: r.root, bytes: 1000)
        try age(rootDerived, hours: 48)

        await r.manager.sweepIdleBuilds()

        #expect(!r.exists(package) && !r.exists(vm) && !r.exists(derived))
        for path in kept { #expect(r.exists(path), "\(path)") }
        #expect(r.exists(rootBuild) && r.exists(rootDerived), "the project's own folder is never touched")
        #expect(await r.f.store.session(r.heldSession.id)?.status != .archived)
    }

    @Test func aRecentlyActiveSessionKeepsItsBuilds() async throws {
        let r = try await rig(idleHours: 23)
        defer { r.f.temp.remove() }
        let build = try scratch(r, ".build", in: r.held)
        await r.manager.sweepIdleBuilds()
        #expect(r.exists(build))
    }

    /// Built by hand or in Xcode, which the session's activity doesn't show.
    @Test func aBuildNewerThanTheLimitStays() async throws {
        let r = try await rig(idleHours: 48)
        defer { r.f.temp.remove() }
        let build = try scratch(r, ".build", in: r.held, hours: 2)
        let derived = try r.derivedData("App-held", for: r.held, bytes: 1000)
        try age(derived, hours: 2)
        await r.manager.sweepIdleBuilds()
        #expect(r.exists(build) && r.exists(derived))
    }

    @Test func aTicketInTheWorktreeKeepsItsBuilds() async throws {
        let r = try await rig(idleHours: 48)
        defer { r.f.temp.remove() }
        let build = try scratch(r, ".build", in: r.held)
        let held = r.held
        await r.manager.setTicketWorktrees { [TicketPlace(worktree: held, running: false)] }
        await r.manager.sweepIdleBuilds()
        #expect(r.exists(build))
        await r.manager.setTicketWorktrees { nil }
        await r.manager.sweepIdleBuilds()
        #expect(r.exists(build), "an unreadable queue deletes nothing")
        await r.manager.setTicketWorktrees { [] }
        await r.manager.sweepIdleBuilds()
        #expect(!r.exists(build))
    }

    @Test func zeroHoursTurnsItOff() async throws {
        let r = try await rig(idleHours: 480)
        defer { r.f.temp.remove() }
        let build = try scratch(r, ".build", in: r.held)
        try setConfig(r, #"{"lowSpace": 100, "idleBuildHours": 0}"#)
        let volumes = FakeVolumes()
        volumes.setFree(50)
        await r.manager.setVolumeSpaceForTesting(volumes)
        await r.manager.sweepIdleBuilds()
        await r.manager.checkLowSpace()
        #expect(r.exists(build))
    }

    @Test func lowSpaceClearsSessionsIdleForAnHour() async throws {
        let r = try await rig(idleHours: 2)
        defer { r.f.temp.remove() }
        let build = try scratch(r, ".build", in: r.held)
        try setConfig(r, #"{"lowSpace": 100}"#)
        let volumes = FakeVolumes()
        volumes.track(build)
        await r.manager.setVolumeSpaceForTesting(volumes)
        await r.manager.checkLowSpace()
        #expect(r.exists(build), "enough space: a day's wait applies")

        volumes.setFree(50)
        try await idle(r, hours: 0.5)
        await r.manager.checkLowSpace()
        #expect(r.exists(build), "just used")

        try await idle(r, hours: 2)
        await r.manager.checkLowSpace()
        #expect(!r.exists(build))
        #expect(r.exists(r.held))
    }

    @Test func aSessionWithARunningProgramOrTurnIsNotIdle() async throws {
        let r = try await rig(idleHours: 48)
        defer { r.f.temp.remove() }
        var session = try #require(await r.f.store.session(r.heldSession.id))
        #expect(SessionManager.isIdle(session, since: ManagerFixture.now))
        var terminal = TerminalInfo(
            id: TerminalID(host: session.id.host, local: "t"), name: "server", command: nil, cwd: r.held, state: .running,
            createdAt: ManagerFixture.now)
        session.terminals = [terminal]
        #expect(SessionManager.isIdle(session, since: ManagerFixture.now), "a shell at its prompt")
        terminal.program = ["percolatord"]
        session.terminals = [terminal]
        #expect(!SessionManager.isIdle(session, since: ManagerFixture.now))
        session.terminals = []
        session.status = .running
        #expect(!SessionManager.isIdle(session, since: ManagerFixture.now))
    }

    /// #1734: listed for new worktrees, so nobody may be able to make it again; neither swept nor taken for the limit.
    @Test func aBuildFolderTheProjectNeedsStays() async throws {
        let r = try await rig(idleHours: 48)
        defer { r.f.temp.remove() }
        let needed = try build(r, "packages/A/.build", in: r.held, hours: 48)
        let other = try build(r, "packages/B/.build", in: r.held, hours: 48)
        try GitFixture.write(
            #"{"worktrees": {"setup": {"copy": ["packages/A/.build"]}}}"#, to: ConfigLoader.repositoryFileName, in: r.f.repo)
        try limit(r, toBuilds: 0.1)
        await r.manager.enforceBuildLimit()
        #expect(r.exists(needed) && !r.exists(other))
        await r.manager.sweepIdleBuilds()
        #expect(r.exists(needed))

        try GitFixture.write("{ broken", to: ConfigLoader.repositoryFileName, in: r.f.repo)
        await r.manager.sweepIdleBuilds()
        #expect(r.exists(needed), "the lists can't be read")
    }

    // MARK: Second builds

    /// Unused for 12 h, a coverage build goes while the plain build and the session, active an hour ago, stay.
    @Test func aSecondBuildGoesAfterTwelveHoursHereAndInFreeSlots() async throws {
        let r = try await rig(idleHours: 1)
        defer { r.f.temp.remove() }
        try scratch(r, "packages/App/.build", in: r.held, hours: 13)
        let old = try scratch(r, "packages/App/.build/coverage", in: r.held, hours: 13)
        let used = try scratch(r, "packages/Kit/.build/coverage", in: r.held, hours: 11)
        let free = try scratch(r, ".build/bench", in: r.free, hours: 13)
        let results = try r.write(10, at: r.held + "/packages/App/.build/results/raw.txt")
        try age(r.held + "/packages/App/.build/results", hours: 48)
        let root = try scratch(r, ".build/coverage", in: r.root)

        await r.manager.sweepIdleBuilds()

        #expect(!r.exists(old) && !r.exists(free))
        #expect(r.exists(r.held + "/packages/App/.build/out/blob") && r.exists(used) && r.exists(results) && r.exists(root))
    }

    @Test func aSecondBuildStaysWhileTheSessionWorksOrABuildIsQueued() async throws {
        let r = try await rig(idleHours: 1)
        defer { r.f.temp.remove() }
        let build = try scratch(r, ".build/coverage", in: r.held, hours: 13)
        try await r.f.store.updateSession(r.heldSession.id) { $0.status = .running }
        await r.manager.sweepIdleBuilds()
        #expect(r.exists(build))
        try await r.f.store.updateSession(r.heldSession.id) { $0.status = .idle }
        let held = r.held
        await r.manager.setTicketWorktrees { [TicketPlace(worktree: held, running: false)] }
        await r.manager.sweepIdleBuilds()
        #expect(r.exists(build))
        await r.manager.setTicketWorktrees { [] }
        await r.manager.sweepIdleBuilds()
        #expect(!r.exists(build))
    }

    // MARK: The limit

    private static let blob = 400_000

    /// A build of ~`blob` bytes.
    private func build(_ r: DiskRig, _ relative: String, in checkout: String, hours: Double) throws -> String {
        let folder = checkout + "/" + relative
        try r.write(Self.blob, at: folder + "/out/blob")
        return try scratch(r, relative, in: checkout, hours: hours, blob: false)
    }

    /// `disk.buildLimit` letting `builds` of them stay.
    private func limit(_ r: DiskRig, toBuilds builds: Double) throws {
        try setConfig(r, #"{"lowSpace": 0, "buildLimit": \#(builds * Double(Self.blob) / 1e9)}"#)
    }

    @Test func pastTheLimitTheLongestUnusedFoldersGoFirstAcrossWorktrees() async throws {
        let r = try await rig(idleHours: 2)
        defer { r.f.temp.remove() }
        let newest = try build(r, "packages/A/.build", in: r.held, hours: 2)
        let oldest = try build(r, "packages/B/.build", in: r.held, hours: 6)
        let middle = try build(r, ".build", in: r.free, hours: 4)
        let derived = try r.derivedData("App-held", for: r.held, bytes: Self.blob)
        try age(derived, hours: 5)
        let root = try build(r, ".build", in: r.root, hours: 90)

        try limit(r, toBuilds: 5)
        await r.manager.enforceBuildLimit()
        for path in [newest, oldest, middle, derived] { #expect(r.exists(path), "within the limit: \(path)") }

        try limit(r, toBuilds: 2.5)
        await r.manager.enforceBuildLimit()
        #expect(!r.exists(oldest) && !r.exists(derived))
        #expect(r.exists(middle) && r.exists(newest))
        #expect(r.exists(root), "a project's own folder neither counts nor goes")
    }

    @Test func aBuildKeptInAnotherGoesBeforeIt() async throws {
        let r = try await rig(idleHours: 2)
        defer { r.f.temp.remove() }
        let coverage = try build(r, ".build/coverage", in: r.held, hours: 5)
        let plain = try build(r, ".build", in: r.held, hours: 5)
        try limit(r, toBuilds: 1.5)
        await r.manager.enforceBuildLimit()
        #expect(!r.exists(coverage) && r.exists(plain))
    }

    /// Deleting the outer folder would take the one just used.
    @Test func anOldBuildHoldingARecentOneStays() async throws {
        let r = try await rig(idleHours: 2)
        defer { r.f.temp.remove() }
        let plain = try build(r, ".build", in: r.held, hours: 9)
        let coverage = try build(r, ".build/coverage", in: r.held, hours: 0.5)
        for name in ["", "/workspace-state.json", "/out", "/checkouts"] {
            try FileManager.default.setAttributes(
                [.modificationDate: ManagerFixture.now.addingTimeInterval(-9 * Self.hour)], ofItemAtPath: plain + name)
        }
        try limit(r, toBuilds: 0.1)
        await r.manager.enforceBuildLimit()
        #expect(r.exists(plain) && r.exists(coverage))
    }

    @Test func workInProgressMayPassTheLimit() async throws {
        let r = try await rig(idleHours: 0.5)
        defer { r.f.temp.remove() }
        let active = try build(r, ".build", in: r.held, hours: 5)
        let justBuilt = try build(r, ".build", in: r.free, hours: 0.5)
        try limit(r, toBuilds: 0.1)
        await r.manager.enforceBuildLimit()
        #expect(r.exists(active), "its session was just active")
        #expect(r.exists(justBuilt))

        try await idle(r, hours: 2)
        let held = r.held
        await r.manager.setTicketWorktrees { [TicketPlace(worktree: held, running: false)] }
        await r.manager.enforceBuildLimit()
        #expect(r.exists(active), "a build is queued there")
        await r.manager.setTicketWorktrees { [] }
        await r.manager.enforceBuildLimit()
        #expect(!r.exists(active) && r.exists(justBuilt))
    }

    @Test func zeroIsNoLimit() async throws {
        let r = try await rig(idleHours: 200)
        defer { r.f.temp.remove() }
        let old = try build(r, ".build", in: r.held, hours: 200)
        try setConfig(r, #"{"lowSpace": 0, "buildLimit": 0}"#)
        let volumes = FakeVolumes()
        await r.manager.setVolumeSpaceForTesting(volumes)
        await r.manager.enforceBuildLimit()
        #expect(r.exists(old) && volumes.asked.isEmpty)
    }

    /// A folder is measured again once a build changed it.
    @Test func aGrownBuildIsMeasuredAgain() async throws {
        let r = try await rig(idleHours: 2)
        defer { r.f.temp.remove() }
        let build = try build(r, ".build", in: r.held, hours: 5)
        try limit(r, toBuilds: 2)
        await r.manager.enforceBuildLimit()
        #expect(r.exists(build))
        try r.write(3 * Self.blob, at: build + "/out/more")
        try age(build, hours: 3)
        await r.manager.enforceBuildLimit()
        #expect(!r.exists(build))
    }
}
