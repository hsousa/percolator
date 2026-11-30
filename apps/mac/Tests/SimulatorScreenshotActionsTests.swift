import AppKit
import Foundation
import PercolatorUI
import Testing
import UniformTypeIdentifiers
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

    /// Save… (#392): the panel goes on the clicked window (a sheet, never a free panel behind it), PNG with the flow's
    /// name; the chosen file is written.
    @Test func saveWithPanelPresentsOnTheWindowAndWritesTheChosenFile() async throws {
        let folder = try desktop()
        defer { try? FileManager.default.removeItem(at: folder) }
        let target = folder.appending(path: "picked.png")
        let window = NSWindow()
        window.isReleasedWhenClosed = false
        var seen: [(name: String, types: [UTType], window: NSWindow?)] = []
        var actions = SimulatorScreenshotActions()
        actions.choose = { panel, on in
            seen.append((panel.nameFieldStringValue, panel.allowedContentTypes, on))
            return target
        }
        let url = try await actions.saveWithPanel(Self.png, now: Self.now, window: window)
        #expect(url == target)
        #expect(try Data(contentsOf: target) == Self.png)
        #expect(seen.count == 1)
        #expect(seen.first?.name == SimulatorScreenshotFlow.fileName(at: Self.now))
        #expect(seen.first?.types == [.png])
        #expect(seen.first?.window === window)
    }

    /// The shared flow's Save… (#294): the saver made at the click keeps that window for its panel.
    @Test func theSaverRunsThePanelOnItsWindow() async throws {
        let folder = try desktop()
        defer { try? FileManager.default.removeItem(at: folder) }
        let target = folder.appending(path: "picked.png")
        let window = NSWindow()
        window.isReleasedWhenClosed = false
        var on: [NSWindow?] = []
        var actions = SimulatorScreenshotActions()
        actions.choose = { _, window in
            on.append(window)
            return target
        }
        let saver = actions.saver(window: window)
        #expect(try await saver(Self.png, Self.now) == target)
        #expect(on.count == 1 && on.first! === window)
        #expect(try Data(contentsOf: target) == Self.png)
    }

    @Test func aCancelledPanelWritesNothing() async throws {
        var actions = SimulatorScreenshotActions()
        actions.choose = { _, _ in nil }
        #expect(try await actions.saveWithPanel(Self.png, now: Self.now, window: nil) == nil)
    }

    @Test func aFailedPanelWriteThrows() async {
        let missing = FileManager.default.temporaryDirectory.appending(path: "percolator-missing-\(UUID().uuidString)/x.png")
        var actions = SimulatorScreenshotActions()
        actions.choose = { _, _ in missing }
        await #expect(throws: (any Error).self) { try await actions.saveWithPanel(Self.png, now: Self.now, window: nil) }
    }

    /// #536: a remote simulator's screenshot is quarantined both ways; This Mac's isn't.
    @Test func aRemoteScreenshotIsQuarantinedOnTheDesktopAndWherePicked() async throws {
        let folder = try desktop()
        defer { try? FileManager.default.removeItem(at: folder) }
        var actions = SimulatorScreenshotActions(desktop: { folder })
        let local = try actions.saveDirectly(Self.png, now: Self.now)
        #expect(!TempFolder.isQuarantined(local))

        actions.quarantine = { FileQuarantine(origin: URL(string: "wss://studio.example.com")!) }
        let direct = try actions.saveDirectly(Self.png, now: Self.now)
        #expect(TempFolder.isQuarantined(direct))
        let target = folder.appending(path: "picked.png")
        actions.choose = { _, _ in target }
        let picked = try #require(try await actions.saveWithPanel(Self.png, now: Self.now, window: nil))
        #expect(TempFolder.isQuarantined(picked))
    }

    @Test func aScreenshotThatCantBeQuarantinedIsRemovedAndThrows() async throws {
        let folder = try desktop()
        defer { try? FileManager.default.removeItem(at: folder) }
        struct Refused: Error {}
        var actions = SimulatorScreenshotActions(desktop: { folder })
        actions.quarantine = { FileQuarantine(origin: URL(string: "wss://studio.example.com")!) { _, _ in throw Refused() } }
        #expect(throws: FileQuarantine.Failure.self) { try actions.saveDirectly(Self.png, now: Self.now) }
        let target = folder.appending(path: "picked.png")
        actions.choose = { _, _ in target }
        await #expect(throws: FileQuarantine.Failure.self) { try await actions.saveWithPanel(Self.png, now: Self.now, window: nil) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    @Test func candidatesNumberBeforeTheExtension() {
        #expect(SimulatorScreenshotActions.candidate("Simulator 2026-01-02 at 10.11.12.png", index: 1) == "Simulator 2026-01-02 at 10.11.12.png")
        #expect(SimulatorScreenshotActions.candidate("Simulator 2026-01-02 at 10.11.12.png", index: 2) == "Simulator 2026-01-02 at 10.11.12 2.png")
    }
}
