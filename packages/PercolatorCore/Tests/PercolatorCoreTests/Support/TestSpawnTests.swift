import Darwin
import Foundation
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct TestSpawnTests {
    /// Whether a shell spawned by `TestSpawn` sees `probe`, an inheritable (non-CLOEXEC) descriptor of the test process.
    /// Its exit status says, so a concurrent test holding the descriptor changes nothing.
    private static func childSees(namingTheProbe: Bool) async throws -> Bool {
        var fds: [Int32] = [-1, -1]
        try #require(pipe(&fds) == 0)
        defer { fds.forEach { close($0) } }
        let probe = fds[1]
        try #require(fcntl(probe, F_GETFD) & FD_CLOEXEC == 0)
        let child = try TestSpawn.spawn(["/bin/sh", "-c", "test -e /dev/fd/\(probe)"], inheriting: namingTheProbe ? [probe] : [])
        let status = try #require(await reapChild(child))
        let termination = Termination(waitStatus: status)
        try #require(termination == .exited(0) || termination == .exited(1), "\(termination)")
        return termination == .exited(0)
    }

    @Test func aChildGetsNoUnnamedDescriptorOfTheTestProcess() async throws {
        #expect(try await !Self.childSees(namingTheProbe: false))
    }

    /// The control: the probe does see a descriptor the child holds.
    @Test func aChildGetsTheDescriptorsItIsGiven() async throws {
        #expect(try await Self.childSees(namingTheProbe: true))
    }

    @Test func aMissingExecutableThrows() {
        #expect(throws: POSIXError.self) { try TestSpawn.spawn(["/nonexistent/percolator-test-spawn"]) }
    }
}
