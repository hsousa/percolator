import Foundation
import Testing

/// `ManualClock` lives as four copies (three packages, the Mac app tests) because test targets can't share files (AGENTS.md "Time-based
/// tests"). They must stay byte-identical; a missing copy fails.
@Suite(.timeLimit(.minutes(1))) struct ManualClockSyncTests {
    private static let packages: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // PercolatorProtocolTests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // PercolatorProtocol
        .deletingLastPathComponent() // packages

    static let core = "PercolatorCore/Tests/PercolatorCoreTests/Support/ManualClock.swift"
    static let client = "PercolatorClient/Tests/PercolatorClientTests/Support/ManualClock.swift"
    static let ui = "PercolatorUI/Tests/PercolatorUITests/Support/ManualClock.swift"
    static let mac = "../apps/mac/Tests/Support/ManualClock.swift"

    @Test(arguments: [client, ui, mac])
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
}
