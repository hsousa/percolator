import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// Cleanup never deletes what the project needs (#1734), from the config to each way of cleaning up: the sweep, `disk.usage`,
/// `disk.reclaim`, an idle slot's build output, and the writes that name one. The check itself: `NeededPathsTests`.
@Suite(.timeLimit(.minutes(1))) struct NeededPathsCleanupTests {
    private static let rule = #"{"glob": "results/*", "olderThanDays": 7}"#

    private func config(_ r: DiskRig, _ setup: String?, file: String = ConfigLoader.repositoryFileName) throws {
        let disk = #""disk": {"disposable": [\#(Self.rule)]}"#
        try GitFixture.write("{" + disk + (setup.map { #", "worktrees": {"setup": \#($0)}"# } ?? "") + "}", to: file, in: r.f.repo)
    }

    private func skipped(_ r: DiskRig) async throws -> DiskSkipped {
        try await r.manager.diskSkipped(DiskSkippedParams(projectID: r.project.id))
    }

    /// Read at each sweep, from both files as they resolve: the person's list replaces the shared one.
    @Test func theListsAreReadAtEachSweep() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        let paths = try ["shared", "mine", "none"].map { try r.result($0, in: r.root, daysAgo: 10) }
        try config(r, #"{"copy": ["results/shared/**"], "link": ["results/mine"]}"#)
        #expect(try await skipped(r).paths == ["results/mine", "results/shared"])
        await r.manager.runDisposableSweep(r.project.id)
        #expect(paths.map(r.exists) == [true, true, false])

        try GitFixture.write(#"{"worktrees": {"setup": {"copy": []}}}"#, to: ConfigLoader.localFileName, in: r.f.repo)
        #expect(try await skipped(r).paths == ["results/mine"])
        await r.manager.runDisposableSweep(r.project.id)
        #expect(paths.map(r.exists) == [false, true, false])

        try config(r, nil)
        await r.manager.runDisposableSweep(r.project.id)
        #expect(paths.map(r.exists) == [false, false, false])
    }

    /// The file that can't be read may be the one with the lists: nothing goes, in any way of cleaning up.
    @Test(arguments: ["shared", "user", "global", "denied", "dangling"])
    func anUnreadableConfigDeletesNothing(_ which: String) async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        let old = try r.result("old", in: r.root, daysAgo: 10)
        let held = try r.result("old", in: r.held, daysAgo: 10)
        let local = r.f.repo.appending(path: ConfigLoader.localFileName)
        switch which {
        case "shared": try GitFixture.write("{ broken", to: ConfigLoader.repositoryFileName, in: r.f.repo)
        case "user": try GitFixture.write(#"{"worktrees": {"setup": {"copy": "results/old"}}}"#, to: ConfigLoader.localFileName, in: r.f.repo)
        case "global": try "{ broken".write(to: r.f.paths.configFile, atomically: true, encoding: .utf8)
        case "denied":
            try "{}".write(to: local, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: local.path)
        default: try FileManager.default.createSymbolicLink(atPath: local.path, withDestinationPath: "/nonexistent/config.json")
        }
        await r.manager.runDisposableSweep(r.project.id)
        let usage = try await r.manager.diskUsage(DiskUsageParams(projectID: r.project.id, refresh: true))
        #expect(usage.checkouts.allSatisfy { $0.disposableBytes == 0 })
        let result = try await r.manager.diskReclaim(DiskReclaimParams(projectID: r.project.id, dryRun: false, items: [
            DiskReclaimItem(kind: .automatic), DiskReclaimItem(kind: .slotBuildOutput, path: r.held),
        ]))
        #expect(result.entries.allSatisfy { $0.outcome == .skipped && $0.reason?.contains("settings unreadable") == true }, "\(result.entries)")
        #expect(r.exists(old) && r.exists(held))
        let skipped = try await skipped(r)
        #expect(skipped.paths == nil)
    }

    @Test func sizesAndReclaimsLeaveOutWhatStays() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        try config(r, #"{"copy": ["results/needed/*"]}"#)
        var kept: [String] = [], gone: [String] = []
        for checkout in [r.root, r.held] {
            kept.append(try r.result("needed", in: checkout, bytes: 400_000, daysAgo: 10))
            gone.append(try r.result("old", in: checkout, bytes: 50_000, daysAgo: 10))
        }
        let usage = try await r.manager.diskUsage(DiskUsageParams(projectID: r.project.id, refresh: true))
        for checkout in usage.checkouts where checkout.path != r.free {
            #expect(checkout.disposableBytes >= 50_000 && checkout.disposableBytes < 400_000, "\(checkout.path)")
        }
        let own = try await r.manager.diskUsage(DiskUsageParams(projectID: r.project.id, sessionID: r.heldSession.id))
        #expect(own.checkouts.first?.disposablePaths == ["results/old"])

        func reclaim(_ items: [DiskReclaimItem]?, dryRun: Bool = false) async throws -> [DiskReclaimEntry] {
            try await r.manager.diskReclaim(DiskReclaimParams(projectID: r.project.id, dryRun: dryRun, items: items)).entries
        }
        let slot = DiskReclaimItem(kind: .slotBuildOutput, path: r.held)
        let automatic = DiskReclaimItem(kind: .automatic)
        let candidates = try await reclaim(nil, dryRun: true).filter { [slot, automatic].contains($0.item) }
        #expect(candidates.count == 2 && candidates.allSatisfy { $0.bytes >= 50_000 && $0.bytes < 400_000 }, "\(candidates)")
        let done = try await reclaim([slot, automatic])
        #expect(done.allSatisfy { $0.outcome == .removed && $0.bytes < 400_000 }, "\(done)")
        #expect(kept.allSatisfy(r.exists) && !gone.contains(where: r.exists))
        // Each name once, however many checkouts have it, and a build in one changes nothing.
        let root = r.root
        await r.manager.setTicketWorktrees { [TicketPlace(worktree: root, running: true)] }
        #expect(try await skipped(r) == DiskSkipped(paths: ["results/needed"]))
        await r.manager.setTicketWorktrees { nil }
        #expect(try await skipped(r).paths == nil)
    }

    /// Git failing in one checkout is "can't tell", never "nothing".
    @Test func gitFailingInACheckoutIsNoAnswer() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        try config(r, #"{"copy": ["results/needed/*"]}"#)
        _ = try r.result("needed", in: r.root, daysAgo: 10)
        #expect(try await skipped(r).paths == ["results/needed"])
        try GitFixture.write("not an index", to: ".git/index", in: r.f.repo)
        #expect(try await skipped(r).paths == nil)
    }

    @Test func anUnknownProjectHasNoAnswer() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        await #expect { _ = try await r.manager.diskSkipped(DiskSkippedParams(projectID: ProjectID(host: ManagerFixture.host, local: "ghost"))) } throws: {
            ($0 as? ProtocolError)?.code == .notFound
        }
        let plain = r.f.temp.url.appending(path: "plain", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        let project = try await r.manager.addProject(path: plain.path)
        #expect(try await r.manager.diskSkipped(DiskSkippedParams(projectID: project.id)) == DiskSkipped(paths: []))
    }

    // MARK: Writes

    /// The person's (the Mac's sheet) and an agent's, in both scopes.
    @Test(arguments: [false, true]) func aRuleNamingWhatTheProjectNeedsIsRefused(shared: Bool) async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        try config(r, #"{"copy": ["results/signing/*"], "link": ["vendor"]}"#)
        _ = try r.result("signing", in: r.root, daysAgo: 1)
        let file = r.f.repo.appending(path: shared ? ConfigLoader.repositoryFileName : ConfigLoader.localFileName)
        let before = ManagerFixture.text(file)
        func write(_ glob: String, agent: Bool) async throws {
            let change = SettingChange.set(.rules([DisposableRule(glob: glob, keep: 1)]))
            if agent {
                _ = try await r.manager.agentProjectSettings(session: r.heldSession.id, changes: [.disposable: change], shared: shared)
            } else {
                _ = try await r.f.update(r.project, .disposable, user: shared ? nil : change, shared: shared ? change : nil)
            }
        }
        for (glob, reason) in [
            (".env", "names .env files, which cleanup never deletes"),
            ("vendor", #"names what worktrees.setup.link lists ("vendor"), which cleanup never deletes"#),
            ("results/signing", #"names a folder holding what worktrees.setup.copy lists ("results/signing/*"), which cleanup never deletes"#),
        ] {
            for agent in [false, true] {
                await #expect("\(glob)") { try await write(glob, agent: agent) } throws: {
                    ($0 as? ProtocolError) == ProtocolError(code: .invalidRequest, message: "disk.disposable: rule 1 \"\(glob)\" \(reason)")
                }
            }
        }
        #expect(ManagerFixture.text(file) == before)
        // A broader one is taken, and what it skips is told.
        try await write("results/*", agent: true)
        #expect(try await skipped(r).paths == ["results/signing"])
    }

    /// An agent's call is judged by the lists it leaves, whichever key comes first.
    @Test func oneCallSettingListsAndRulesIsJudgedWhole() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        func rules(_ glob: String) -> SettingChange { .set(.rules([DisposableRule(glob: glob, keep: 1)])) }
        func send(_ changes: [ProjectSettingKey: SettingChange], shared: Bool = false) async throws -> Project {
            try await r.manager.agentProjectSettings(session: r.heldSession.id, changes: changes, shared: shared)
        }
        await #expect(throws: ProtocolError.self) { try await send([.disposable: rules("vendor"), .setupLink: .set(.strings([" vendor "]))]) }
        #expect(ManagerFixture.text(r.f.localFile) == nil, "nothing of it is written")

        _ = try await send([.setupLink: .set(.strings(["vendor"]))], shared: true)
        await #expect(throws: ProtocolError.self) { try await send([.disposable: rules("vendor")]) }
        let moved = try await send([.disposable: rules("vendor"), .setupLink: .set(.strings([]))])
        #expect(moved.settings?[.disposable].user == .rules([DisposableRule(glob: "vendor", keep: 1)]))
        // Unset, the shared list applies again.
        await #expect(throws: ProtocolError.self) { try await send([.disposable: rules("vendor"), .setupLink: .remove]) }
        let cleared = try await send([.disposable: .remove, .setupLink: .remove])
        #expect(cleared.settings?[.disposable].user == nil)
    }

    /// A call changing both the lists and the rules never leaves, between its writes or after one that failed, rules that
    /// delete what neither its old nor its new settings would.
    @Test func aCallChangingBothNeverAppliesOldRulesToNewLists() async throws {
        let r = try await DiskRig.make()
        defer { r.f.temp.remove() }
        // No rules of the fixture's own: they would apply once the call's are gone.
        try GitFixture.write("{}", to: ConfigLoader.repositoryFileName, in: r.f.repo)
        let rules = SettingChange.set(.rules([DisposableRule(glob: "results/*", olderThanDays: 1)]))
        func send(_ changes: [ProjectSettingKey: SettingChange]) async throws {
            _ = try await r.manager.agentProjectSettings(session: r.heldSession.id, changes: changes, shared: false)
        }
        try await send([.setupLink: .set(.strings(["results/models"])), .disposable: rules])
        let events = r.f.hub.subscribe()
        try await send([.setupLink: .remove, .disposable: .remove])
        try await send([.setupLink: .set(.strings(["results/models"])), .disposable: rules])
        _ = try await r.f.store.updateProject(r.project.id) { $0.name = "marker" }
        var seen = 0
        for await event in events {
            guard case .projectUpserted(let project) = event.event else { continue }
            if project.name == "marker" { break }
            seen += 1
            let applies = project.settings?[.disposable].effective?.rulesValue?.isEmpty == false
            let linked = project.settings?[.setupLink].effective?.stringsValue == ["results/models"]
            #expect(!applies || linked, "rules without the list")
        }
        #expect(seen > 2)
    }
}
