import Foundation
import PercolatorVT
import Testing

/// The pinned libghostty-vt binary target links and works (ADR 0049, #1384), and the pin, the manifest and the linked
/// library agree.
@Suite(.timeLimit(.minutes(1))) struct GhosttyVtSmokeTests {
    /// `<repo>/` (this file is `<repo>/packages/PercolatorCore/Tests/PercolatorVTTests/GhosttyVtSmokeTests.swift`).
    static let repo = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    /// `KEY=value` lines of `scripts/ghostty-vt/pin`, comments skipped.
    static func pin() throws -> [String: String] {
        let text = try String(contentsOf: repo.appending(path: "scripts/ghostty-vt/pin"), encoding: .utf8)
        var values: [String: String] = [:]
        for line in text.split(separator: "\n") where !line.hasPrefix("#") {
            let parts = line.split(separator: "=", maxSplits: 1)
            if parts.count == 2 { values[String(parts[0])] = String(parts[1]) }
        }
        return values
    }

    @Test func styledLineReadsBackThroughTheFormatter() throws {
        let terminal = try VTTerminal(columns: 80, rows: 24)
        terminal.write(Array("plain \u{1b}[1;31mbold red\u{1b}[0m done\r\n".utf8))
        #expect(try terminal.formatted(.plain) == "plain bold red done")
        let vt = try terminal.formatted(.vt)
        #expect(vt.contains("bold red"))
        // The style comes back as SGR: bold and red, before the styled text.
        let styled = try #require(vt.range(of: "bold red"))
        let prefix = vt[..<styled.lowerBound]
        #expect(prefix.contains("\u{1b}["), "no SGR before the styled text: \(vt.debugDescription)")
        #expect(prefix.contains("1") && prefix.contains("31"), "no bold red SGR: \(vt.debugDescription)")
    }

    @Test func emptyTerminalFormatsAsEmpty() throws {
        #expect(try VTTerminal(columns: 10, rows: 2).formatted(.plain) == "")
    }

    @Test func zeroSizeIsRefused() {
        #expect(throws: VTError.self) { try VTTerminal(columns: 0, rows: 24) }
    }

    @Test func linkedLibraryIsThePinnedVersion() throws {
        let version = try #require(try Self.pin()["GHOSTTY_VT_VERSION"])
        #expect(VTLibrary.version == version)
    }

    /// Package.swift's binary target downloads the pinned version's release asset.
    @Test func manifestURLIsThePinnedRelease() throws {
        let version = try #require(try Self.pin()["GHOSTTY_VT_VERSION"])
        let manifest = try String(contentsOf: Self.repo.appending(path: "packages/PercolatorCore/Package.swift"), encoding: .utf8)
        #expect(manifest.contains("/releases/download/deps/ghostty-vt-\(version)/GhosttyVt.xcframework.zip"))
    }
}
