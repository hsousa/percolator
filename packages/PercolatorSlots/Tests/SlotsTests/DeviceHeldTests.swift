import Foundation
@testable import Slots
import Testing

/// `DeviceStore.isHeld` (#1018): the daemon's probe that never takes a lease.
@Suite(.timeLimit(.minutes(1))) struct DeviceHeldTests {
    let root = TempRoot()
    var store: DeviceStore { DeviceStore(root: root.url) }
    var lockFile: URL { root.url.appending(path: "devices/A.lock") }

    private func makeLockFile() throws {
        try FileManager.default.createDirectory(at: lockFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        #expect(FileManager.default.createFile(atPath: lockFile.path, contents: nil))
    }

    @Test func aLockHeldByAnotherDescriptorReadsAsHeld() throws {
        try makeLockFile()
        let holder = ForeignHolder(lockFile)
        #expect(store.isHeld(udid: "A") == true)
        holder.crash()
    }

    @Test func aLeaseReadsAsHeldAndTheProbeDoesNotDisturbIt() async throws {
        let claim = DeviceClaim(udid: "", pid: 7, label: "job", project: "p", worktree: "/w", since: Date())
        let result = try await store.acquire(udids: ["A"], claim: claim, deadline: .now) { _ in }
        guard case .acquired(let lease) = result else { Issue.record("not acquired"); return }
        #expect(store.isHeld(udid: "A") == true)
        #expect(store.isHeld(udid: "A") == true)
        #expect(isLockedElsewhere(lockFile))
        lease.release()
    }

    @Test func aFreeLockFileIsNotHeld() throws {
        try makeLockFile()
        #expect(store.isHeld(udid: "A") == false)
    }

    @Test func aMissingLockFileIsNotHeldAndStaysMissing() {
        #expect(store.isHeld(udid: "A") == false)
        #expect(!FileManager.default.fileExists(atPath: root.url.appending(path: "devices").path))
    }

    @Test func anythingThatCannotBeProbedIsUnknown() throws {
        try FileManager.default.createDirectory(at: lockFile, withIntermediateDirectories: true)
        #expect(store.isHeld(udid: "A") == nil, "not a regular file")
        #expect(store.isHeld(udid: "../A") == nil, "never a path")
        #expect(store.isHeld(udid: "") == nil)
    }
}
