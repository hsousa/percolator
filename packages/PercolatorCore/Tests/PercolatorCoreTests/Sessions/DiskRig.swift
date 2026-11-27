import Foundation
import PercolatorProtocol
import Slots
@testable import PercolatorCore

/// A pooled project for `disk.usage`/`disk.reclaim` (#804): the root, a held slot (`held`) and a free slot (`free`), a
/// committed `.gitignore` for `results/`, the rule `results/*` older than 7 days, and a real `WorktreeArtifactCleaner`
/// over a temp DerivedData, a temp xcslot simulator registry and a fake `simctl list`.
struct DiskRig {
    let f: ManagerFixture
    let project: Project
    let heldSession: Session
    /// Canonical slot paths.
    let held: String
    let free: String
    let derived: URL
    let registry: SimRegistry
    let runner: SimctlRunner
    let devices: URL

    var manager: SessionManager { f.manager }
    var root: String { f.repo.canonicalized.path }

    static let day: TimeInterval = 86_400

    static func make() async throws -> DiskRig {
        let temp = try TempDir()
        let derived = temp.url.appending(path: "DerivedData", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: derived, withIntermediateDirectories: true)
        let registry = SimRegistry(root: temp.url.appending(path: "xcslot", directoryHint: .isDirectory))
        let runner = SimctlRunner()
        runner.replies["--json"] = CommandResult(status: 0, stdout: #"{"devices": {}}"#, stderr: "")
        let cleaner = WorktreeArtifactCleaner(
            derivedData: { derived }, home: temp.url.appending(path: "home", directoryHint: .isDirectory), sims: { registry }, runner: runner,
            now: { ManagerFixture.now })
        let f = try await ManagerFixture.make(cleaner: cleaner, worktreeReuse: true)
        try GitFixture.write("results/\n", to: ".gitignore", in: f.repo)
        try await GitFixture.git(["add", ".gitignore"], in: f.repo)
        try await GitFixture.git(["commit", "-m", "ignore"], in: f.repo)
        try GitFixture.write(#"{"disk": {"disposable": [{"glob": "results/*", "olderThanDays": 7}]}}"#, to: ".percolator.json", in: f.repo)
        let project = try await f.manager.addProject(path: f.repo.path)
        let heldSession = try await create(f, project, "held")
        let freed = try await create(f, project, "freed")
        _ = try await f.manager.archiveSession(SessionArchiveParams(sessionID: freed.id, removeWorktree: true, force: false))
        await f.manager.waitForWorktreeCleanups(project.id)
        await f.manager.waitForDisposableSweeps(project.id)
        // The archive also queued the ownerless sweep, which deletes expired private simulators (#1019): left running,
        // it would delete the ones a test stages next (#1037).
        await f.manager.waitForOwnerlessSweeps()
        return DiskRig(
            f: f, project: project, heldSession: heldSession, held: try slotPath(heldSession), free: try slotPath(freed),
            derived: derived, registry: registry, runner: runner, devices: temp.url.appending(path: "Devices", directoryHint: .isDirectory)
        )
    }

    static func create(_ f: ManagerFixture, _ project: Project, _ name: String) async throws -> Session {
        try await f.manager.createSession(
            SessionCreateParams(projectID: project.id, name: name, workspace: .newWorktree(branch: nil, baseRef: nil))
        ).session
    }

    static func slotPath(_ session: Session) throws -> String {
        guard case let .worktree(raw, _, _, _) = session.workspace else { throw CocoaError(.fileNoSuchFile) }
        return URL(fileURLWithPath: raw, isDirectory: true).canonicalized.path
    }

    func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    /// A file of `bytes` at `path`, its folders made.
    @discardableResult
    func write(_ bytes: Int, at path: String) throws -> String {
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: bytes).write(to: url)
        return path
    }

    /// `results/<name>` in `checkout` holding `bytes`, dated `daysAgo` before the fixture's now.
    @discardableResult
    func result(_ name: String, in checkout: String, bytes: Int = 50_000, daysAgo: Double) throws -> String {
        let folder = checkout + "/results/" + name
        try write(bytes, at: folder + "/payload")
        try FileManager.default.setAttributes(
            [.modificationDate: ManagerFixture.now.addingTimeInterval(-daysAgo * Self.day)], ofItemAtPath: folder)
        return folder
    }

    /// A DerivedData folder whose workspace lies in `checkout`.
    @discardableResult
    func derivedData(_ name: String, for checkout: String, bytes: Int) throws -> String {
        let folder = derived.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let plist = try PropertyListSerialization.data(
            fromPropertyList: ["WorkspacePath": checkout + "/App.xcodeproj"], format: .xml, options: 0)
        try plist.write(to: folder.appending(path: "info.plist"))
        try write(bytes, at: folder.appending(path: "Build/blob").path)
        return folder.path
    }

    /// The device folders of simulators `simctl list` reports, by udid.
    struct Simulator {
        var udid: String
        var state: String
    }

    /// Registers `udid` to `checkout` and gives it a device folder of `bytes` plus both caches (`cacheBytes` each).
    func simulator(_ udid: String, for checkout: String, bytes: Int, cacheBytes: Int) throws {
        try registry.register(udid: udid, worktree: checkout)
        let data = devices.appending(path: "\(udid)/data").path
        try write(bytes, at: data + "/Library/Preferences/blob")
        try write(cacheBytes, at: cacheDirectory(udid, "coresymbolicationd") + "/blob")
        try write(cacheBytes, at: cacheDirectory(udid, "PRBPosterExtensionDataStore") + "/blob")
    }

    /// A private simulator of `checkout` last used `daysAgo` before the fixture's now, with a device folder of `bytes`.
    @discardableResult
    func privateSimulator(_ udid: String, for checkout: String, bytes: Int = 60_000, daysAgo: Double) throws -> String {
        try registry.register(
            udid: udid, worktree: checkout, name: "ptr-\(udid)", now: ManagerFixture.now.addingTimeInterval(-daysAgo * Self.day))
        try write(bytes, at: devices.appending(path: "\(udid)/data/blob").path)
        return devices.appending(path: udid).path
    }

    var deletedSimulators: [String] { runner.simctlCalls.filter { $0.dropFirst().first == "delete" }.compactMap(\.last) }

    func cacheDirectory(_ udid: String, _ which: String) -> String {
        let data = devices.appending(path: "\(udid)/data").path
        return which == "coresymbolicationd"
            ? data + "/Library/Caches/com.apple.coresymbolicationd"
            : data + "/Containers/Data/Application/APP/Library/Application Support/PRBPosterExtensionDataStore"
    }

    /// What the fake `simctl list devices --json` answers from now on.
    func setSimulators(_ simulators: [Simulator]) {
        let entries = simulators.map { sim in
            #"{"udid": "\#(sim.udid)", "state": "\#(sim.state)", "name": "ptr-\#(sim.udid)", "isAvailable": true, "#
                + #""dataPath": "\#(devices.appending(path: "\(sim.udid)/data").path)"}"#
        }
        runner.replies["--json"] = CommandResult(
            status: 0, stdout: #"{"devices": {"com.apple.CoreSimulator.SimRuntime.iOS-27-0": ["# + entries.joined(separator: ",") + "]}}",
            stderr: "")
    }

    func handler() -> RequestHandler {
        RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)
    }
}
