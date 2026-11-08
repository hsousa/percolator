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
}
