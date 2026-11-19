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

    @Test func theSystemReaderReadsTheVolumeOfAnExistingFolderAndNothingForAMissingOne() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let space = try #require(SystemVolumeSpace().space(of: temp.url))
        #expect(space.total > 0)
        #expect(space.free > 0 && space.free <= space.total)
        #expect(!space.mountPath.isEmpty)
        #expect(SystemVolumeSpace().space(of: temp.url.appending(path: "gone")) == nil)
    }
}
