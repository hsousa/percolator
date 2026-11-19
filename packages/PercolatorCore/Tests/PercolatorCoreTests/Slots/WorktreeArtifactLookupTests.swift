import Foundation
import Slots
import Testing
@testable import PercolatorCore

/// `WorktreeArtifactCleaner.artifacts(of:)` (#804): read-only, each artifact to the deepest checkout holding it.
@Suite(.timeLimit(.minutes(1))) struct WorktreeArtifactLookupTests {
    typealias Rig = WorktreeArtifactCleanerTests.Rig

    @Test func eachArtifactGoesToTheDeepestCheckoutAndNothingIsDeleted() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let outer = rig.temp.url.appending(path: "outer").canonicalized.path
        let inner = outer + "/nested/wt"
        try FileManager.default.createDirectory(atPath: inner, withIntermediateDirectories: true)
        try rig.folder("outer-app", workspace: outer + "/App.xcodeproj")
        try rig.folder("inner-app", workspace: inner + "/App.xcodeproj")
        try rig.folder("elsewhere", workspace: "/elsewhere/App.xcodeproj")
        try rig.registry.register(udid: "IN", worktree: inner)
        try rig.registry.register(udid: "OUT", worktree: outer)
        try rig.registry.register(udid: "FAR", worktree: "/elsewhere")
        let runner = SimctlRunner()
        runner.replies["--json"] = CommandResult(status: 0, stdout: #"""
            {"devices": {"r": [{"udid": "IN", "state": "Shutdown", "dataPath": "/sims/IN/data"},
                               {"udid": "OUT", "state": "Booted", "dataPath": "/sims/OUT/data"}]}}
            """#, stderr: "")
        let derived = rig.derived

        let found = await rig.cleaner(runner, derivedData: { derived }).artifacts(of: [outer, inner])

        #expect(Set(found.keys) == [outer, inner])
        #expect(found[inner]?.derivedData.map(\.lastPathComponent) == ["inner-app"])
        #expect(found[outer]?.derivedData.map(\.lastPathComponent) == ["outer-app"])
        #expect(found[inner]?.simulators == [RegisteredSimulator(udid: "IN", directory: URL(fileURLWithPath: "/sims/IN", isDirectory: true), isShutDown: true)])
        #expect(found[outer]?.simulators.map(\.isShutDown) == [false])
        #expect(rig.exists("inner-app") && rig.exists("outer-app"))
        #expect(try rig.registry.entries().count == 3)
    }

    @Test func anUnlistedSimulatorIsNeverShutDown() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let checkout = rig.temp.url.appending(path: "wt").canonicalized.path
        try FileManager.default.createDirectory(atPath: checkout, withIntermediateDirectories: true)
        try rig.registry.register(udid: "U", worktree: checkout)
        let runner = SimctlRunner()
        runner.replies["--json"] = CommandResult(status: 1, stdout: "", stderr: "boom")
        let derived = rig.derived

        let found = await rig.cleaner(runner, derivedData: { derived }).artifacts(of: [checkout])

        let simulator = try #require(found[checkout]?.simulators.first)
        #expect(!simulator.isShutDown)
        #expect(simulator.directory.path == rig.home.appending(path: "Library/Developer/CoreSimulator/Devices/U").path)
        #expect(await rig.cleaner(runner, derivedData: { derived }).artifacts(of: []).isEmpty)
    }

    @Test func aThrowingSimctlListLeavesEverySimulatorRunning() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let checkout = rig.temp.url.appending(path: "wt").canonicalized.path
        try FileManager.default.createDirectory(atPath: checkout, withIntermediateDirectories: true)
        try rig.registry.register(udid: "U", worktree: checkout)
        let runner = SimctlRunner()
        runner.throwing = ["--json"]
        let derived = rig.derived
        let found = await rig.cleaner(runner, derivedData: { derived }).artifacts(of: [checkout])
        #expect(found[checkout]?.simulators.map(\.isShutDown) == [false])
    }

    @Test func aCleanerWithoutLookupFindsNothing() async {
        #expect(await RecordingCleaner().artifacts(of: ["/somewhere"]).isEmpty)
    }
}
