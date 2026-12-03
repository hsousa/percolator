import Foundation
@testable import PercolatorCore
import Testing

@Suite(.timeLimit(.minutes(1)))
struct PercolatorCoreVersionTests {
    private static func app(in root: URL, info: [String: Any]?) throws -> URL {
        let contents = root.appending(path: "Percolator.app/Contents", directoryHint: .isDirectory)
        let helpers = contents.appending(path: "Helpers", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: helpers, withIntermediateDirectories: true)
        if let info {
            let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            try data.write(to: contents.appending(path: "Info.plist"))
        }
        return helpers
    }

    @Test func helpersInAnAppReportTheAppShortVersion() throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let helpers = try Self.app(in: dir.url, info: ["CFBundleShortVersionString": "26.1", "CFBundleVersion": "42"])
        #expect(PercolatorCoreVersion.resolve(executableDirectory: helpers) == "26.1")
    }

    @Test func bareExecutableReportsDev() throws {
        let dir = try TempDir()
        defer { dir.remove() }
        #expect(PercolatorCoreVersion.resolve(executableDirectory: dir.url) == "dev")
        #expect(PercolatorCoreVersion.resolve(executableDirectory: nil) == "dev")
    }

    @Test func helpersWithoutUsableInfoPlistReportDev() throws {
        let dir = try TempDir()
        defer { dir.remove() }
        #expect(PercolatorCoreVersion.resolve(executableDirectory: try Self.app(in: dir.url.appending(path: "a"), info: nil)) == "dev")
        let noVersion = try Self.app(in: dir.url.appending(path: "b"), info: ["CFBundleVersion": "42"])
        #expect(PercolatorCoreVersion.resolve(executableDirectory: noVersion) == "dev")
        let empty = try Self.app(in: dir.url.appending(path: "c"), info: ["CFBundleShortVersionString": ""])
        #expect(PercolatorCoreVersion.resolve(executableDirectory: empty) == "dev")
        let garbage = try Self.app(in: dir.url.appending(path: "d"), info: nil)
        try Data("not a plist".utf8).write(to: garbage.deletingLastPathComponent().appending(path: "Info.plist"))
        #expect(PercolatorCoreVersion.resolve(executableDirectory: garbage) == "dev")
    }

    @Test func helpersOutsideContentsIsNotAnApp() throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let helpers = dir.url.appending(path: "Helpers", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: helpers, withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(fromPropertyList: ["CFBundleShortVersionString": "9"], format: .xml, options: 0)
        try data.write(to: dir.url.appending(path: "Info.plist"))
        #expect(PercolatorCoreVersion.resolve(executableDirectory: helpers) == "dev")
    }

    @Test func packageTestsRunOutsideAnAppSoCurrentIsDev() {
        #expect(PercolatorCoreVersion.current == "dev")
    }
}
