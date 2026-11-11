import Foundation
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct DaemonArgumentsTests {
    static let helpers = URL(fileURLWithPath: "/Applications/Percolator.app/Contents/Helpers", isDirectory: true)

    @Test func noFlagMeansNoHelper() {
        let arguments = DaemonArguments(["percolatord"], executableDirectory: Self.helpers)
        #expect(arguments.menuBarHelper == nil)
        #expect(arguments.problems.isEmpty)
    }

    @Test func aRelativePathIsResolvedNextToTheDaemon() {
        let arguments = DaemonArguments(
            ["percolatord", "--menu-bar", "Percolator Menu.app/Contents/MacOS/Percolator Menu"], executableDirectory: Self.helpers
        )
        #expect(arguments.menuBarHelper?.path == "/Applications/Percolator.app/Contents/Helpers/Percolator Menu.app/Contents/MacOS/Percolator Menu")
        #expect(arguments.problems.isEmpty)
    }

    @Test func anAbsolutePathIsKept() {
        let arguments = DaemonArguments(["percolatord", "--menu-bar", "/tmp/helper"], executableDirectory: Self.helpers)
        #expect(arguments.menuBarHelper?.path == "/tmp/helper")
    }

    @Test(arguments: [["percolatord", "--menu-bar"], ["percolatord", "--menu-bar", ""], ["percolatord", "--menu-bar", "--other"]])
    func aFlagWithoutAPathIsReportedAndIgnored(argv: [String]) {
        let arguments = DaemonArguments(argv, executableDirectory: Self.helpers)
        #expect(arguments.menuBarHelper == nil)
        #expect(arguments.problems == ["--menu-bar needs the helper's path; no menu bar helper"])
    }

    @Test func aRelativePathWithoutAnExecutableDirectoryIsReported() {
        let arguments = DaemonArguments(["percolatord", "--menu-bar", "X.app/Contents/MacOS/X"], executableDirectory: nil)
        #expect(arguments.menuBarHelper == nil)
        #expect(arguments.problems == ["can't resolve --menu-bar X.app/Contents/MacOS/X: the daemon's own path is unknown"])
    }

    @Test func otherArgumentsAreIgnored() {
        let arguments = DaemonArguments(["percolatord", "--verbose", "--menu-bar", "/tmp/h", "extra"], executableDirectory: nil)
        #expect(arguments.menuBarHelper?.path == "/tmp/h")
        #expect(arguments.problems.isEmpty)
    }

    @Test func theExecutableDirectoryIsTheRunningBinarysFolder() throws {
        let directory = try #require(ExecutableLocation.directory())
        let binary = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        #expect(directory.path == binary.deletingLastPathComponent().path)
        #expect(FileManager.default.fileExists(atPath: directory.appending(path: binary.lastPathComponent).path))
    }

    @Test func thePersonServiceIsReadAlongsideTheMenuBar() {
        let arguments = DaemonArguments(
            ["percolatord", "--menu-bar", "/tmp/h", "--person-service", "com.example.daemon.person"], executableDirectory: Self.helpers
        )
        #expect(arguments.personService == "com.example.daemon.person")
        #expect(arguments.menuBarHelper?.path == "/tmp/h")
        #expect(arguments.problems.isEmpty)
    }

    @Test func noPersonServiceFlagMeansNoRendezvous() {
        #expect(DaemonArguments(["percolatord", "--menu-bar", "/tmp/h"], executableDirectory: Self.helpers).personService == nil)
    }

    @Test(arguments: [["percolatord", "--person-service"], ["percolatord", "--person-service", ""], ["percolatord", "--person-service", "--menu-bar"]])
    func aPersonServiceFlagWithoutANameIsReportedAndIgnored(argv: [String]) {
        let arguments = DaemonArguments(argv, executableDirectory: Self.helpers)
        #expect(arguments.personService == nil)
        #expect(arguments.problems.contains("--person-service needs the Mach service name; no person rendezvous"))
    }

    @Test func theEqualsFormIsNotRecognised() {
        let arguments = DaemonArguments(["percolatord", "--menu-bar=/tmp/helper"], executableDirectory: Self.helpers)
        #expect(arguments.menuBarHelper == nil)
        #expect(arguments.problems.isEmpty)
    }
}
