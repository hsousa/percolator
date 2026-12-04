import Foundation
import Testing

/// `ManualClock` lives as six copies (five packages, the Mac app tests) because test targets can't share files (AGENTS.md "Time-based
/// tests"). They must stay byte-identical; a missing copy fails.
// 3 minutes: a repo scan grows with the repo (71 s on the 3-core CI runner, #1234).
@Suite(.timeLimit(.minutes(3)), .offThePool) struct ManualClockSyncTests {
    private static let packages: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // PercolatorProtocolTests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // PercolatorProtocol
        .deletingLastPathComponent() // packages

    static let core = "PercolatorCore/Tests/PercolatorCoreTests/Support/ManualClock.swift"
    static let client = "PercolatorClient/Tests/PercolatorClientTests/Support/ManualClock.swift"
    static let ui = "PercolatorUI/Tests/PercolatorUITests/Support/ManualClock.swift"
    static let mac = "../apps/mac/Tests/Support/ManualClock.swift"
    static let protocolTests = "PercolatorProtocol/Tests/PercolatorProtocolTests/Support/ManualClock.swift"
    static let slots = "PercolatorSlots/Tests/SlotsTests/ManualClock.swift"

    @Test(arguments: [client, ui, mac, protocolTests, slots])
    func copiesAreIdentical(copy: String) throws {
        let corePath = Self.packages.appendingPathComponent(Self.core)
        let copyPath = Self.packages.appendingPathComponent(copy)
        let coreData = try #require(FileManager.default.contents(atPath: corePath.path), "missing \(Self.core)")
        let copyData = try #require(FileManager.default.contents(atPath: copyPath.path), "missing \(copy)")
        #expect(
            coreData == copyData,
            "ManualClock copies diverged: edit one, then `cp packages/\(Self.core) packages/\(copy)` (or the reverse) so they match"
        )
    }

    /// `TestTiming.swift` (`waitFor`, `staysFalse(for:)`, `TestTiming.prompt`; #774) has a copy in every test target that waits.
    static let timing = "PercolatorCore/Tests/PercolatorCoreTests/Support/TestTiming.swift"
    static let timingCopies = [
        "PercolatorCore/Tests/PercolatorSimWorkerKitTests/TestTiming.swift",
        "PercolatorClient/Tests/PercolatorClientTests/Support/TestTiming.swift",
        "PercolatorUI/Tests/PercolatorUITests/Support/TestTiming.swift",
        "PercolatorProtocol/Tests/PercolatorProtocolTests/Support/TestTiming.swift",
        "PercolatorSlots/Tests/SlotsTests/TestTiming.swift",
        "../apps/mac/Tests/Support/TestTiming.swift",
    ]

    @Test(arguments: timingCopies)
    func testTimingCopiesAreIdentical(copy: String) throws {
        let corePath = Self.packages.appendingPathComponent(Self.timing)
        let copyPath = Self.packages.appendingPathComponent(copy)
        let coreData = try #require(FileManager.default.contents(atPath: corePath.path), "missing \(Self.timing)")
        let copyData = try #require(FileManager.default.contents(atPath: copyPath.path), "missing \(copy)")
        #expect(
            coreData == copyData,
            "TestTiming copies diverged: edit one, then `cp packages/\(Self.timing) packages/\(copy)` (or the reverse) so they match"
        )
    }
}
