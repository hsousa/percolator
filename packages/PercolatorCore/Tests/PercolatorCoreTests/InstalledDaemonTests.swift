import Foundation
import Testing
@testable import PercolatorCore

/// #1611: a daemon launchd started from another copy of the app (an update's unpacked copy, an exported build) runs the
/// installed app's instead.
@Suite(.timeLimit(.minutes(1))) struct InstalledDaemonTests {
    /// Real folders in a temp dir: `Applications` and a `Caches/…/Installation` copy, each app with its bundle id.
    private struct Apps {
        let temp: TempDir
        var folder: URL { temp.url.resolvingSymlinksInPath().appending(path: "Applications", directoryHint: .isDirectory) }
        var userFolder: URL { temp.url.resolvingSymlinksInPath().appending(path: "UserApplications", directoryHint: .isDirectory) }
        var unpackedFolder: URL {
            temp.url.resolvingSymlinksInPath().appending(path: "Caches/org.sparkle-project.Sparkle/Installation/a/b", directoryHint: .isDirectory)
        }

        init() throws { temp = try TempDir() }

        /// Makes `<folder>/Percolator.app` and returns its daemon.
        @discardableResult
        func add(in folder: URL, id: String = "com.example.app", build: String? = "100") throws -> URL {
            let contents = folder.appending(path: "Percolator.app/Contents")
            let daemon = contents.appending(path: "Helpers/percolatord")
            try FakeExecutable.install("#!/bin/sh\nexit 0\n", at: daemon)
            var info = ["CFBundleIdentifier": id]
            info["CFBundleVersion"] = build
            let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            try plist.write(to: contents.appending(path: "Info.plist"))
            return daemon
        }

        func target(_ path: String?, launchAgent: Bool = true, isTrusted: (URL) -> Bool = { _ in true }) -> String? {
            InstalledDaemon.target(path: path, launchAgent: launchAgent, applicationFolders: [folder, userFolder], isTrusted: isTrusted)?.path
        }
    }

    @Test func theUpdatersCopyGivesWayToTheInstalledApp() throws {
        let apps = try Apps()
        defer { apps.temp.remove() }
        let unpacked = try apps.add(in: apps.unpackedFolder)
        let installed = try apps.add(in: apps.folder)
        #expect(apps.target(unpacked.path) == installed.path)
    }

    @Test func anExportedBuildGivesWayToTheInstalledApp() throws {
        let apps = try Apps()
        defer { apps.temp.remove() }
        let exported = try apps.add(in: apps.temp.url.appending(path: "build/export"))
        let installed = try apps.add(in: apps.folder)
        #expect(apps.target(exported.path) == installed.path)
    }

    @Test func thePersonsOwnApplicationsFolderComesSecond() throws {
        let apps = try Apps()
        defer { apps.temp.remove() }
        let unpacked = try apps.add(in: apps.unpackedFolder)
        let own = try apps.add(in: apps.userFolder)
        #expect(apps.target(unpacked.path) == own.path)
        let shared = try apps.add(in: apps.folder)
        #expect(apps.target(unpacked.path) == shared.path)
        // A refused first candidate leaves the second.
        #expect(apps.target(unpacked.path, isTrusted: { $0.path != shared.path }) == own.path)
    }

    /// Never a loop: what it switches to stays.
    @Test func anInstalledDaemonStays() throws {
        let apps = try Apps()
        defer { apps.temp.remove() }
        let installed = try apps.add(in: apps.folder)
        let own = try apps.add(in: apps.userFolder)
        #expect(apps.target(installed.path) == nil)
        #expect(apps.target(own.path) == nil)
    }

    /// A link in the Applications folder to a copy elsewhere: running it would find itself outside again, forever.
    @Test func aLinkToACopyElsewhereIsNeverRun() throws {
        let apps = try Apps()
        defer { apps.temp.remove() }
        let exports = apps.temp.url.appending(path: "build/export")
        let exported = try apps.add(in: exports)
        let unpacked = try apps.add(in: apps.unpackedFolder)
        try FileManager.default.createDirectory(at: apps.folder, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: apps.folder.appending(path: "Percolator.app"), withDestinationURL: exports.appending(path: "Percolator.app"))
        #expect(apps.target(exported.path) == nil)
        #expect(apps.target(unpacked.path) == nil)
    }

    static let builds: [(own: String?, installed: String?, switches: Bool)] = [
        ("100", "99", false), ("100", "100", true), ("99", "100", true), ("9", "10", true),
        (nil, "100", false), ("100", nil, false), ("x", "100", false),
    ]

    /// A newer build opened from Downloads or an export keeps its daemon: the installed one would be too old for its app
    /// (a restart loop) and for the state it already wrote.
    @Test(arguments: InstalledDaemonTests.builds)
    func anotherCopyNeverGivesWayToAnOlderBuild(own: String?, installed: String?, switches: Bool) throws {
        let apps = try Apps()
        defer { apps.temp.remove() }
        let copy = try apps.add(in: apps.temp.url.appending(path: "Downloads"), build: own)
        let daemon = try apps.add(in: apps.folder, build: installed)
        #expect(apps.target(copy.path) == (switches ? daemon.path : nil))
    }

    /// The updater's copy isn't installed yet: the app still running is the older one.
    @Test func theUpdatersNewerCopyGivesWayToTheOlderInstalledApp() throws {
        let apps = try Apps()
        defer { apps.temp.remove() }
        let unpacked = try apps.add(in: apps.unpackedFolder, build: "101")
        let installed = try apps.add(in: apps.folder, build: "100")
        #expect(apps.target(unpacked.path) == installed.path)
    }

    /// An update puts another file at the installed daemon's path: the old code runs on, whatever its version says.
    @Test func anInstalledDaemonWhoseFileWasReplacedIsStale() throws {
        let apps = try Apps()
        defer { apps.temp.remove() }
        let installed = try apps.add(in: apps.folder)
        let started = try #require(FileIdentity(path: installed.path))
        func replaced(_ path: String, _ identity: FileIdentity?) -> Bool {
            InstalledDaemon.wasReplaced(path: path, startedAs: identity, applicationFolders: [apps.folder])
        }
        #expect(!replaced(installed.path, started))
        #expect(!replaced(installed.path, nil))
        try FileManager.default.removeItem(at: installed)
        // Gone is `exists`' to say.
        #expect(!replaced(installed.path, started))
        try Data("new".utf8).write(to: installed)
        #expect(replaced(installed.path, started))
        // A build elsewhere (Xcode's products) is replaced at every build: never stale for it.
        #expect(!InstalledDaemon.wasReplaced(path: installed.path, startedAs: started, applicationFolders: [apps.userFolder]))
        #expect(ExecutableHealth.isStale(path: StaleExecutableTests.installed, exists: { _ in true }, replaced: { _ in true }))
        #expect(!ExecutableHealth.isStale(path: StaleExecutableTests.installed, exists: { _ in true }, replaced: { _ in false }))
    }

    @Test func onlyTheLaunchAgentSwitches() throws {
        let apps = try Apps()
        defer { apps.temp.remove() }
        let unpacked = try apps.add(in: apps.unpackedFolder)
        try apps.add(in: apps.folder)
        #expect(apps.target(unpacked.path, launchAgent: false) == nil)
        #expect(apps.target("/Users/p/Code/percolator/.build/debug/percolatord") == nil)
        #expect(apps.target(nil) == nil)
    }

    /// Debug and Release have distinct bundle ids: neither ever runs the other's daemon.
    @Test func anotherAppsBundleIsNeverRun() throws {
        let apps = try Apps()
        defer { apps.temp.remove() }
        let debug = try apps.add(in: apps.unpackedFolder, id: "com.example.app.debug")
        try apps.add(in: apps.folder)
        #expect(apps.target(debug.path) == nil)
    }

    @Test func aMissingOrUntrustedInstalledDaemonIsNeverRun() throws {
        let apps = try Apps()
        defer { apps.temp.remove() }
        let unpacked = try apps.add(in: apps.unpackedFolder)
        #expect(apps.target(unpacked.path) == nil)
        let installed = try apps.add(in: apps.folder)
        #expect(apps.target(unpacked.path, isTrusted: { _ in false }) == nil)
        try FileManager.default.removeItem(at: installed)
        #expect(apps.target(unpacked.path) == nil)
    }

    @Test func aFileWithoutThisProcessesSignatureIsNotTrusted() throws {
        let apps = try Apps()
        defer { apps.temp.remove() }
        #expect(!InstalledDaemon.hasOwnSignature(try apps.add(in: apps.folder)))
        #expect(!InstalledDaemon.hasOwnSignature(URL(fileURLWithPath: "/bin/ls")))
        #expect(!InstalledDaemon.hasOwnSignature(apps.folder.appending(path: "missing")))
    }

    /// Same identifier and signer: this very executable meets its own requirement.
    @Test func thisProcessesOwnFileIsTrusted() throws {
        #expect(InstalledDaemon.hasOwnSignature(URL(fileURLWithPath: try #require(ExecutableLocation.path()))))
    }

    @Test func switchingKeepsTheArguments() {
        var calls: [(String, [String])] = []
        let arguments = ["percolatord", "--menu-bar", "Percolator Menu.app/Contents/MacOS/Percolator Menu", "--person-service", "x.person"]
        InstalledDaemon.switchTo(URL(fileURLWithPath: "/Applications/Percolator.app/Contents/Helpers/percolatord"), arguments: arguments) { calls.append(($0, $1)) }
        #expect(calls.map(\.0) == ["/Applications/Percolator.app/Contents/Helpers/percolatord"])
        #expect(calls.map(\.1) == [arguments])
        InstalledDaemon.switchTo(nil, arguments: arguments) { calls.append(($0, $1)) }
        #expect(calls.count == 1)
    }

    /// A process nobody's LaunchAgent started is never replaced: this one goes on after the call.
    @Test func aProcessLaunchdDidntStartGoesOn() throws {
        InstalledDaemon.switchIfNeeded(launchAgent: false)
        #expect(!InstalledDaemon.startedByLaunchd(launchAgent: false))
        // With the real folders and signature check: the same bundle id is nowhere in them.
        let apps = try Apps()
        defer { apps.temp.remove() }
        let copy = try apps.add(in: apps.unpackedFolder, id: "com.example.never-installed")
        #expect(InstalledDaemon.target(path: copy.path, launchAgent: true) == nil)
    }

    /// The real `execv` returns only when it fails: the daemon then runs on.
    @Test func aFailedSwitchReturns() {
        InstalledDaemon.switchTo(URL(fileURLWithPath: "/nonexistent/percolatord"), arguments: ["percolatord"])
    }

    /// Started before the app was installed: a restart would bring the installed one, so the welcome says stale.
    @Test func aCopyWithAnInstalledDaemonToRunIsStale() {
        let copy = "/Users/p/build/export/Percolator.app/Contents/Helpers/percolatord"
        #expect(ExecutableHealth.isStale(path: copy, exists: { _ in true }, installed: { _ in URL(fileURLWithPath: StaleExecutableTests.installed) }))
        #expect(!ExecutableHealth.isStale(path: copy, exists: { _ in true }, installed: { _ in nil }))
    }
}
