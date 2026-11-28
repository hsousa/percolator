import Foundation
import Testing
@testable import PercolatorCore

/// The use locks this home's daemons share (#1029; daemon state since #1060).
@Suite(.timeLimit(.minutes(1))) struct SimUseStoreTests {
    private let udid = "AAAAAAAA-0000-4000-8000-000000000001"

    private func withStore(_ body: (SimUseStore) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "uses-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(SimUseStore(root: root))
    }

    @Test func aDeviceNobodyEverUsedIsFreeAndAskingCreatesNothing() throws {
        try withStore { store in
            #expect(store.isUsed(udid: udid) == false)
            #expect(!FileManager.default.fileExists(atPath: store.root.path))
        }
    }

    @Test func sharersCoexistAndAnyOfThemRefusesAClaim() throws {
        try withStore { store in
            let first = try #require(try store.share(udid: udid))
            let second = try #require(try store.share(udid: udid))
            #expect(store.isUsed(udid: udid) == true)
            #expect(try store.claim(udid: udid) == nil)
            first.release()
            #expect(store.isUsed(udid: udid) == true)
            #expect(try store.claim(udid: udid) == nil)
            second.release()
            second.release()
            #expect(store.isUsed(udid: udid) == false)
            #expect(try store.claim(udid: udid) != nil)
        }
    }

    @Test func aClaimRefusesSharersAndOtherClaims() throws {
        try withStore { store in
            let claim = try #require(try store.claim(udid: udid))
            #expect(store.isUsed(udid: udid) == true)
            #expect(try store.share(udid: udid) == nil)
            #expect(try store.claim(udid: udid) == nil)
            claim.release()
            #expect(try store.share(udid: udid) != nil)
        }
    }

    @Test func aDroppedLockIsReleased() throws {
        try withStore { store in
            _ = try store.share(udid: udid)
            #expect(store.isUsed(udid: udid) == false)
        }
    }

    @Test func letterCaseNamesTheSameDevice() throws {
        try withStore { store in
            let use = try store.share(udid: udid.lowercased())
            #expect(store.isUsed(udid: udid) == true)
            use?.release()
        }
    }

    @Test(arguments: ["", "a/b", "../x"]) func aUdidThatNamesNoFileIsRefusedAndUnknown(udid: String) throws {
        try withStore { store in
            #expect(store.isUsed(udid: udid) == nil)
            #expect(throws: (any Error).self) { try store.share(udid: udid) }
            #expect(throws: (any Error).self) { try store.claim(udid: udid) }
        }
    }

    @Test func aLockThatIsNotAFileIsUnknown() throws {
        try withStore { store in
            try FileManager.default.createDirectory(at: store.root.appending(path: "uses/\(udid).lock"), withIntermediateDirectories: true)
            #expect(store.isUsed(udid: udid) == nil)
            #expect(throws: (any Error).self) { try store.share(udid: udid) }
        }
    }

    /// `flock` fails on a FIFO: an error, never mistaken for free or held.
    @Test func aPlantedFifoIsRefusedAndUnknown() throws {
        try withStore { store in
            try FileManager.default.createDirectory(at: store.root.appending(path: "uses"), withIntermediateDirectories: true)
            try #require(mkfifo(store.root.appending(path: "uses/\(udid).lock").path, 0o600) == 0)
            #expect(store.isUsed(udid: udid) == nil)
            #expect(throws: (any Error).self) { try store.share(udid: udid) }
        }
    }
}
