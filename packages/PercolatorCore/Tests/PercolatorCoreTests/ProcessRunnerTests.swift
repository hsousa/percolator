import Foundation
import Testing
@testable import PercolatorCore

@Suite struct ProcessRunnerTests {
    @Test func runsWithAnExplicitEnvironment() async throws {
        let result = try await ProcessRunner().run(
            URL(fileURLWithPath: "/usr/bin/env"), arguments: [], currentDirectory: nil, environment: ["ONLY": "this"], timeout: nil
        )
        #expect(result.status == 0)
        #expect(result.stdout == "ONLY=this\n")
    }

    @Test(.timeLimit(.minutes(1)))
    func killsACommandThatOutlivesItsTimeout() async throws {
        let start = ContinuousClock.now
        await #expect(throws: CommandTimedOut(timeout: .milliseconds(200))) {
            try await ProcessRunner().run(
                URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"], currentDirectory: nil, environment: nil, timeout: .milliseconds(200)
            )
        }
        #expect(ContinuousClock.now - start < .seconds(10))
    }

    @Test func aCommandWithinItsTimeoutCompletes() async throws {
        let result = try await ProcessRunner().run(
            URL(fileURLWithPath: "/bin/echo"), arguments: ["hi"], currentDirectory: nil, environment: nil, timeout: .seconds(10)
        )
        #expect(result == CommandResult(status: 0, stdout: "hi\n", stderr: ""))
    }
}
