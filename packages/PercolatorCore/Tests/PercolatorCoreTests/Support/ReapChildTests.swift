import Darwin
import Foundation
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct ReapChildTests {
    @Test func reapsAChildAndReturnsItsStatus() async throws {
        let pid = try TestSpawn.spawn(["/usr/bin/false"])
        #expect(await reapChild(pid).map { Termination(waitStatus: $0) } == .exited(1))
    }

    @Test func aProcessThatIsNotOurChildIsNil() async {
        #expect(await reapChild(1) == nil)
    }

    /// The wait on a child that never exits ends with the caller's cancellation (the test's time limit), not with it.
    @Test func cancellingTheCallerEndsTheWait() async throws {
        let pid = try TestSpawn.spawn(["/bin/sleep", "600"])
        let wait = Task { await reapChild(pid) }
        wait.cancel()
        #expect(await wait.value == nil)
        kill(pid, SIGKILL) // its waiting thread reaps it now
    }
}
