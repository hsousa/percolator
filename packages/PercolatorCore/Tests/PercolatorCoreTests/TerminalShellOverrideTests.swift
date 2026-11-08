import Foundation
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct TerminalShellOverrideTests {
    @Test func honoursAnExecutableShellInADebugBuild() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let shell = temp.url.appending(path: "shell")
        try "#!/bin/sh\n".write(to: shell, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shell.path)
        let environment = ["PERCOLATOR_TERMINAL_SHELL": shell.path]
        #expect(TerminalShellOverride.url(environment: environment, debug: true) == shell)
    }

    @Test func aReleaseBuildIgnoresIt() throws {
        let environment = ["PERCOLATOR_TERMINAL_SHELL": "/bin/sh"]
        #expect(TerminalShellOverride.url(environment: environment, debug: false) == nil)
    }

    @Test func unsetEmptyOrNonExecutableIsNil() {
        #expect(TerminalShellOverride.url(environment: [:], debug: true) == nil)
        #expect(TerminalShellOverride.url(environment: ["PERCOLATOR_TERMINAL_SHELL": ""], debug: true) == nil)
        #expect(TerminalShellOverride.url(environment: ["PERCOLATOR_TERMINAL_SHELL": "/nonexistent/shell"], debug: true) == nil)
    }
}
