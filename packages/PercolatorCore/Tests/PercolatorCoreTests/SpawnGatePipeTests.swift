import Foundation
import Testing
@testable import PercolatorCore

/// A pipe made for a command must not leak into a `ManagedProcess` spawned meanwhile (it would hold the write end open
/// after the command exited, and the reader would never see EOF: #297).
@Suite(.timeLimit(.minutes(1))) struct SpawnGatePipeTests {
    @Test func aRunnerPipeIsCloseOnExecOnBothEnds() {
        let pipe = SpawnGate.makePipe()
        defer {
            try? pipe.fileHandleForReading.close()
            try? pipe.fileHandleForWriting.close()
        }
        for handle in [pipe.fileHandleForReading, pipe.fileHandleForWriting] {
            #expect(fcntl(handle.fileDescriptor, F_GETFD) & FD_CLOEXEC != 0)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aCommandStillGetsItsStdioAndInput() async throws {
        let result = try await ProcessRunner().run(
            URL(fileURLWithPath: "/bin/cat"), arguments: [], currentDirectory: nil, environment: nil, timeout: .seconds(30),
            input: Data("hi".utf8)
        )
        #expect(result.status == 0 && result.stdout == "hi")
    }

    /// Why `ProcessRunner` spawns outside the gate (#424): Foundation's `Process` gives its child stdio only, so a
    /// descriptor another spawn path is still configuring (not yet CLOEXEC) can't leak into it.
    @Test(.timeLimit(.minutes(1)))
    func aCommandInheritsNoDescriptorBeyondStdio() async throws {
        var fds: [Int32] = [-1, -1]
        try #require(pipe(&fds) == 0)
        defer { fds.forEach { close($0) } }
        #expect(fcntl(fds[1], F_GETFD) & FD_CLOEXEC == 0, "inheritable, as a pipe mid-setup is")
        let result = try await ProcessRunner().run(
            URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "echo leaked >&\(fds[1]) && echo open"], currentDirectory: nil,
            environment: nil, timeout: .seconds(30)
        )
        #expect(result.status != 0 && result.stdout.isEmpty, "\(result)")
    }
}
