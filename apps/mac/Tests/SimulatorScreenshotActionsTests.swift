import AppKit
import Foundation
import PercolatorUI
import Testing
@testable import Percolator_Dev

@MainActor @Suite(.timeLimit(.minutes(1))) struct SimulatorScreenshotActionsTests {
    static let png = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func desktop() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "percolator-desktop-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func copyReplacesThePasteboardWithThePNG() {
        let pasteboard = NSPasteboard(name: .init("percolator-test-\(UUID())"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("old", forType: .string)
        SimulatorScreenshotActions(pasteboard: pasteboard).copy(Self.png)
        #expect(pasteboard.data(forType: .png) == Self.png)
        #expect(pasteboard.string(forType: .string) == nil)
    }

    @Test func saveDirectlyWritesTheFlowsNameAndNeverOverwrites() throws {
        let folder = try desktop()
        defer { try? FileManager.default.removeItem(at: folder) }
        let actions = SimulatorScreenshotActions(desktop: { folder })
        let name = SimulatorScreenshotFlow.fileName(at: Self.now)
        let first = try actions.saveDirectly(Self.png, now: Self.now)
        #expect(first.lastPathComponent == name)
        let second = try actions.saveDirectly(Data([9]), now: Self.now)
        #expect(second.lastPathComponent == String(name.dropLast(4)) + " 2.png")
        let third = try actions.saveDirectly(Data([8]), now: Self.now)
        #expect(third.lastPathComponent == String(name.dropLast(4)) + " 3.png")
        #expect(try Data(contentsOf: first) == Self.png)
        #expect(try Data(contentsOf: second) == Data([9]))
    }

    @Test func saveDirectlyIntoAMissingFolderThrows() {
        let missing = FileManager.default.temporaryDirectory.appending(path: "percolator-missing-\(UUID().uuidString)/Desktop")
        #expect(throws: (any Error).self) { try SimulatorScreenshotActions(desktop: { missing }).saveDirectly(Self.png, now: Self.now) }
    }

    @Test func candidatesNumberBeforeTheExtension() {
        #expect(SimulatorScreenshotActions.candidate("Simulator 2026-01-02 at 10.11.12.png", index: 1) == "Simulator 2026-01-02 at 10.11.12.png")
        #expect(SimulatorScreenshotActions.candidate("Simulator 2026-01-02 at 10.11.12.png", index: 2) == "Simulator 2026-01-02 at 10.11.12 2.png")
    }
}
