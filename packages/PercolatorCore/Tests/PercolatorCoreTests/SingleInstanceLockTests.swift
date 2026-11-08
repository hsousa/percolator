import Foundation
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct SingleInstanceLockTests {
    @Test func releaseFreesTheLockEvenWhileADuplicateDescriptorIsOpen() throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let path = dir.url.appending(path: "daemon.lock").path
        let first = try SingleInstanceLock(path: path)
        // Stands in for a forked child that still holds a copy of the descriptor: close() alone wouldn't unlock.
        let duplicate = first.duplicateDescriptor()
        #expect(duplicate >= 0)
        defer { close(duplicate) }
        #expect(throws: DaemonError.self) { try SingleInstanceLock(path: path) }
        first.release()
        _ = try SingleInstanceLock(path: path)
    }
}
