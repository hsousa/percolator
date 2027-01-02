import Foundation
import Testing
@testable import PercolatorCore

/// What Xcode test runs leave without naming a checkout (ADR 0079).
@Suite(.timeLimit(.minutes(1))) struct XcodeTestLeftoversTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let hash = "abcdefghijklmnopqrstuvwxyzab"

    private struct Rig {
        let temp: TempDir
        init() throws { temp = try TempDir() }
        var derived: URL { temp.url.appending(path: "DerivedData", directoryHint: .isDirectory) }
        var logs: URL { temp.url.appending(path: "tmp", directoryHint: .isDirectory) }

        func make(_ folder: URL, _ paths: [String], daysAgo: Double) throws {
            for path in paths {
                try FileManager.default.createDirectory(at: folder.appending(path: path), withIntermediateDirectories: true)
            }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var all = [folder]
            for path in paths {
                let parts = path.split(separator: "/")
                for end in parts.indices { all.append(folder.appending(path: parts[...end].joined(separator: "/"))) }
            }
            for url in all { try age(url, daysAgo: daysAgo) }
        }

        func age(_ url: URL, daysAgo: Double) throws {
            let date = XcodeTestLeftoversTests.now.addingTimeInterval(-daysAgo * 86_400)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        }

        func sweep() -> [String] {
            XcodeTestLeftovers.sweep(derivedData: derived, logs: logs, now: XcodeTestLeftoversTests.now)
                .map { ($0 as NSString).lastPathComponent }
        }
    }

    @Test func logArchivesGoAfterADay() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.make(rig.logs.appending(path: "test-session-systemlogs-old.logarchive"), ["Extra"], daysAgo: 1.5)
        try rig.make(rig.logs.appending(path: "test-session-systemlogs-new.logarchive"), ["Extra"], daysAgo: 0.5)
        try rig.make(rig.logs.appending(path: "mine.logarchive"), [], daysAgo: 30)
        try rig.make(rig.temp.url.appending(path: "elsewhere"), ["kept"], daysAgo: 30)
        let link = rig.logs.appending(path: "test-session-systemlogs-link.logarchive")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: rig.temp.url.appending(path: "elsewhere"))

        #expect(rig.sweep() == ["test-session-systemlogs-old.logarchive"])
        #expect(FileManager.default.fileExists(atPath: rig.temp.url.appending(path: "elsewhere/kept").path))
    }

    @Test func derivedDataHoldingOnlyResultsGoesAfterThreeDays() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        func folder(_ name: String) -> URL { rig.derived.appending(path: name) }
        try rig.make(folder("App-\(Self.hash)"), ["Logs/Test/a.xcresult", "TestResults"], daysAgo: 4)
        try rig.make(folder("Recent-\(Self.hash)"), ["Logs/Test"], daysAgo: 2)
        try rig.make(folder("Built-\(Self.hash)"), ["Logs/Test", "Build"], daysAgo: 30)
        try rig.make(folder("Empty-\(Self.hash)"), [], daysAgo: 30)
        try rig.make(folder("ModuleCache.noindex"), ["Logs"], daysAgo: 30)
        // An old folder a run just wrote a result into.
        try rig.make(folder("Reused-\(Self.hash)"), ["Logs/Test/a.xcresult"], daysAgo: 30)
        try rig.age(folder("Reused-\(Self.hash)/Logs/Test"), daysAgo: 0)
        try rig.make(folder("Owned-\(Self.hash)"), ["Logs"], daysAgo: 30)
        try Data().write(to: folder("Owned-\(Self.hash)/info.plist"))
        try rig.age(folder("Owned-\(Self.hash)"), daysAgo: 30)

        #expect(rig.sweep() == ["App-\(Self.hash)"])
    }

    @Test func missingFoldersAreNothingToSweep() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        #expect(rig.sweep().isEmpty)
    }
}
