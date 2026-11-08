import Foundation
import Testing

/// `ManualClock` lives as two copies because SwiftPM can't share files between test targets (AGENTS.md "Time-based tests").
/// They must stay byte-identical; a missing copy fails.
@Suite(.timeLimit(.minutes(1))) struct ManualClockSyncTests {
    private static let packages: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // PercolatorProtocolTests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // PercolatorProtocol
        .deletingLastPathComponent() // packages

    static let core = "PercolatorCore/Tests/PercolatorCoreTests/Support/ManualClock.swift"
    static let client = "PercolatorClient/Tests/PercolatorClientTests/Support/ManualClock.swift"

    @Test func copiesAreIdentical() throws {
        let corePath = Self.packages.appendingPathComponent(Self.core)
        let clientPath = Self.packages.appendingPathComponent(Self.client)
        let coreData = try #require(FileManager.default.contents(atPath: corePath.path), "missing \(Self.core)")
        let clientData = try #require(FileManager.default.contents(atPath: clientPath.path), "missing \(Self.client)")
        #expect(
            coreData == clientData,
            "ManualClock copies diverged: edit one, then `cp packages/\(Self.core) packages/\(Self.client)` (or the reverse) so they match"
        )
    }
}
