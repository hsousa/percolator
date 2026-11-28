import Foundation
import SlotsClient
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
        var inSim = FakeSimRegistry.sim("IN", worktree: inner)
        inSim.directory = "/sims/IN"
        rig.registry.update {
            $0.sims = [inSim, FakeSimRegistry.sim("OUT", worktree: outer, state: "Booted"), FakeSimRegistry.sim("FAR", worktree: "/elsewhere")]
        }
        let derived = rig.derived

        let found = await rig.cleaner(derivedData: { derived }).artifacts(of: [outer, inner])

        #expect(Set(found.keys) == [outer, inner])
        #expect(found[inner]?.derivedData.map(\.lastPathComponent) == ["inner-app"])
        #expect(found[outer]?.derivedData.map(\.lastPathComponent) == ["outer-app"])
        #expect(found[inner]?.simulators == [RegisteredSimulator(udid: "IN", directory: URL(fileURLWithPath: "/sims/IN", isDirectory: true), isShutDown: true)])
        #expect(found[outer]?.simulators.map(\.isShutDown) == [false])
        #expect(rig.exists("inner-app") && rig.exists("outer-app"))
        #expect(rig.registry.sims.count == 3)
        #expect(rig.registry.requests.allSatisfy { if case .list = $0 { true } else { false } }, "read-only")
    }

    @Test func aFailedDeviceListLeavesEverySimulatorRunning() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let checkout = rig.temp.url.appending(path: "wt").canonicalized.path
        try FileManager.default.createDirectory(atPath: checkout, withIntermediateDirectories: true)
        rig.registry.update {
            $0.sims = [FakeSimRegistry.sim("U", worktree: checkout, expired: true)]
            $0.unlisted = true
        }
        let derived = rig.derived

        let found = await rig.cleaner(derivedData: { derived }).artifacts(of: [checkout])

        let simulator = try #require(found[checkout]?.simulators.first)
        #expect(!simulator.isShutDown && !simulator.isExpired)
        #expect(simulator.directory.path == rig.home.appending(path: "Library/Developer/CoreSimulator/Devices/U").path)
        #expect(await rig.cleaner(derivedData: { derived }).artifacts(of: []).isEmpty)
    }

    @Test func aCleanerWithoutLookupFindsNothing() async {
        #expect(await RecordingCleaner().artifacts(of: ["/somewhere"]).isEmpty)
    }
}
