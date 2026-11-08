import Foundation
import Testing
@testable import PercolatorCore

/// Whether the daemon names prompt-first sessions at all: on in Release, off in a DEBUG daemon only with
/// `PERCOLATOR_AUTONAME=0` (UI-test daemons, unless a suite tests naming), and off in a `Daemon` nobody asked it of.
@Suite(.timeLimit(.minutes(1))) struct AutoNameSwitchTests {
    @Test func theSwitchIsAlwaysOnInReleaseAndOffInDebugOnlyForZero() {
        #expect(AutoNameSwitch.isEnabled(environment: [:], debug: false))
        #expect(AutoNameSwitch.isEnabled(environment: ["PERCOLATOR_AUTONAME": "0"], debug: false))
        #expect(AutoNameSwitch.isEnabled(environment: [:], debug: true))
        #expect(!AutoNameSwitch.isEnabled(environment: ["PERCOLATOR_AUTONAME": "0"], debug: true))
        #expect(AutoNameSwitch.isEnabled(environment: ["PERCOLATOR_AUTONAME": "1"], debug: true))
        #expect(AutoNameSwitch.isEnabled(environment: ["PERCOLATOR_AUTONAME": ""], debug: true))
    }

    @Test func aDaemonHasANamerOnlyWhenAskedFor() async throws {
        for autoName in [false, true] {
            let temp = try TempDir()
            defer { temp.remove() }
            let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
            let daemon = try await Daemon(
                paths: paths, version: "test", environment: { ["PATH": "/usr/bin:/bin"] }, terminalShell: nil, registry: ProcessGroupRegistry(),
                autoName: autoName
            )
            #expect(await daemon.hasNamer == autoName)
            await daemon.stop()
        }
        // The default (every existing test daemon): no namer, so no extra `claude` is ever started.
        let temp = try TempDir()
        defer { temp.remove() }
        let daemon = try await Daemon(
            paths: PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory)), version: "test",
            environment: { [:] }, terminalShell: nil, registry: ProcessGroupRegistry()
        )
        #expect(await !daemon.hasNamer)
        await daemon.stop()
    }
}
