import Foundation
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct GitHardeningTests {
    @Test func gitNeverPromptsAndTakesNoOptionalLocks() async throws {
        let runner = StubRunner(status: 0, stdout: "")
        try await Git(runner: runner).run(["status", "--porcelain"], in: URL(fileURLWithPath: "/tmp"))
        let environment = try #require(runner.calls.first?.environment)
        #expect(environment["GIT_TERMINAL_PROMPT"] == "0")
        #expect(environment["GIT_OPTIONAL_LOCKS"] == "0")
    }

    @Test func gitKeepsTheDaemonsEnvironment() async throws {
        let runner = StubRunner(status: 0, stdout: "")
        try await Git(runner: runner).run(["status"], in: URL(fileURLWithPath: "/tmp"))
        let environment = try #require(runner.calls.first?.environment)
        #expect(environment["PATH"] == ProcessInfo.processInfo.environment["PATH"])
    }

    @Test func everyGitRunHasADeadline() async throws {
        let runner = StubRunner(status: 0, stdout: "")
        let directory = URL(fileURLWithPath: "/tmp")
        try await Git(runner: runner, timeout: .seconds(7)).run(["status"], in: directory)
        try await Git(runner: runner, timeout: .seconds(7)).run(["status"], in: directory, timeout: .seconds(9))
        try await Git(runner: runner).run(["status"], in: directory)
        let timeouts = runner.calls.map(\.timeout)
        #expect(timeouts[0] == .seconds(7))
        #expect(timeouts[1] == .seconds(9))
        #expect(timeouts[2] == Git.defaultTimeout)
    }

    @Test func aGitThatOutlivesItsDeadlineThrowsTimedOut() async throws {
        let sleeper = URL(fileURLWithPath: "/bin/sleep")
        await #expect(throws: CommandTimedOut(timeout: .milliseconds(200))) {
            try await Git(executable: sleeper, timeout: .milliseconds(200)).run(["30"], in: URL(fileURLWithPath: "/tmp"))
        }
    }

    @Test func aRealGitRunStillWorksWithTheHardenedEnvironment() async throws {
        let output = try await Git().run(["--version"], in: URL(fileURLWithPath: "/tmp"))
        #expect(output.hasPrefix("git version"))
    }
}
