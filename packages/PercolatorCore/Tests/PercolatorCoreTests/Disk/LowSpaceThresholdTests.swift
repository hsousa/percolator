import Foundation
import Testing
@testable import PercolatorCore

/// `disk.lowSpace` threshold (#803, ADR 0017): default max(50 GB, 5% of the volume), `0` off.
@Suite(.timeLimit(.minutes(1))) struct LowSpaceThresholdTests {
    private static let gb: Int64 = 1_000_000_000

    @Test func theDefaultIsFiftyGBOrFivePercentOfTheVolumeWhicheverIsMore() {
        #expect(LowSpaceThreshold.bytes(configuredGB: nil, total: 500 * Self.gb) == 50 * Self.gb)
        #expect(LowSpaceThreshold.bytes(configuredGB: nil, total: 1000 * Self.gb) == 50 * Self.gb)
        #expect(LowSpaceThreshold.bytes(configuredGB: nil, total: 2000 * Self.gb) == 100 * Self.gb)
        #expect(LowSpaceThreshold.bytes(configuredGB: nil, total: 4000 * Self.gb + 20) == 200 * Self.gb + 1)
    }

    @Test func aConfiguredValueWinsAndZeroTurnsItOff() {
        #expect(LowSpaceThreshold.bytes(configuredGB: 20, total: 4000 * Self.gb) == 20 * Self.gb)
        #expect(LowSpaceThreshold.bytes(configuredGB: 12.5, total: 4000 * Self.gb) == 12_500_000_000)
        #expect(LowSpaceThreshold.bytes(configuredGB: 0, total: 4000 * Self.gb) == nil)
    }

    @Test func aHugeConfiguredValueIsCappedInsteadOfOverflowing() {
        #expect(LowSpaceThreshold.bytes(configuredGB: 1e10, total: 4000 * Self.gb) == .max)
        #expect(LowSpaceThreshold.bytes(configuredGB: 1e300, total: 4000 * Self.gb) == .max)
    }

    /// `disk.buildLimit` (ADR 0080).
    @Test func theBuildLimitIsAnEighthOfTheVolumeOrFiftyGBUnlessSet() {
        for (total, limit) in [(256, 50), (512, 64), (1000, 125), (2000, 250), (8000, 1000)] as [(Int64, Int64)] {
            #expect(BuildLimit.bytes(configuredGB: nil, total: total * Self.gb) == limit * Self.gb)
        }
        #expect(BuildLimit.bytes(configuredGB: 4000, total: 8000 * Self.gb) == 4000 * Self.gb)
        #expect(BuildLimit.bytes(configuredGB: 0, total: 8000 * Self.gb) == nil)
        #expect(BuildLimit.bytes(configuredGB: 1e300, total: 8000 * Self.gb) == .max)
    }

    @Test func theSystemReaderReadsTheVolumeOfAnExistingFolderAndNothingForAMissingOne() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let space = try #require(SystemVolumeSpace().space(of: temp.url))
        #expect(space.total > 0)
        #expect(space.free > 0 && space.free <= space.total)
        #expect(!space.mountPath.isEmpty)
        // What is free now, not what macOS could purge: other writers move it a little between the two reads.
        var stats = statfs()
        #expect(statfs(temp.url.path, &stats) == 0)
        let free = Int64(stats.f_bavail) * Int64(stats.f_bsize)
        #expect(abs(space.free - free) < 5 * Self.gb)
        #expect(SystemVolumeSpace().space(of: temp.url.appending(path: "gone")) == nil)
    }
}
