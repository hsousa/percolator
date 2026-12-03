import Darwin
import Foundation
import Synchronization
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// Autosave outcomes reach every holder (#1204): a failed write is reported until a later one lands, and `revision` says
/// what is on disk.
@Suite(.timeLimit(.minutes(1))) struct EditorSaveOutcomeTests {
    typealias Rig = EditorBuffersTests.Rig

    /// Whether the flaky writer fails.
    final class Failing: Sendable {
        private let state = Mutex(true)
        var isOn: Bool { state.withLock { $0 } }
        func turnOff() { state.withLock { $0 = false } }
    }

    /// A writer failing (ENOSPC, nothing written) while `failing` is on, else the real one.
    static func flakyWriter(_ failing: Failing) -> @Sendable (URL, String, Bool, String?) -> EditorDisk.Written {
        { url, text, bom, expected in
            guard !failing.isOn else {
                var info = stat()
                _ = stat(url.path, &info)
                return .failed(ENOSPC, stamp: FileReader.stamp(info))
            }
            return EditorDisk.write(url, text: text, bom: bom, expected: expected)
        }
    }

    /// The next save outcome pushed to a holder (ops and states before it skipped).
    static func nextSaved(_ pushes: inout AsyncStream<EditorPush>.Iterator) async -> EditorSaved? {
        while let push = await pushes.next() {
            if case .saved(let saved) = push { return saved }
        }
        return nil
    }

    @Test func aWriteReportsTheRevisionItPutOnDisk() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let file = try rig.write("a.txt", "a")
        let hold = try await rig.open(file)
        let buffer = try #require(hold.opened.buffer)
        // A fresh buffer is the file: on disk at its revision, no failure.
        #expect(buffer.savedRevision == 0)
        #expect(buffer.saveFailure == nil)
        var pushes = try #require(hold.pushes).makeAsyncIterator()

        _ = try await rig.edit(hold, base: 0, [TextOp(offset: 1, length: 0, text: "b")])
        await rig.passDebounce()
        let saved = await Self.nextSaved(&pushes)
        #expect(saved == EditorSaved(sessionID: EditorBuffersTests.session, bufferID: buffer.bufferID, epoch: buffer.epoch, revision: 1))
        #expect(rig.contents(file) == "ab")
    }

    @Test func aFailedWriteReachesEveryHolderUntilALaterWriteLands() async throws {
        let failing = Failing()
        let rig = try Rig(writer: Self.flakyWriter(failing))
        defer { rig.temp.remove() }
        let file = try rig.write("a.txt", "a")
        let first = try await rig.open(file)
        let second = try await rig.open(file)
        var firstPushes = try #require(first.pushes).makeAsyncIterator()
        var secondPushes = try #require(second.pushes).makeAsyncIterator()

        _ = try await rig.edit(first, base: 0, [TextOp(offset: 1, length: 0, text: "b")])
        await rig.passDebounce()
        let failed = await Self.nextSaved(&firstPushes)
        #expect(failed?.revision == 0)
        #expect(failed?.failure == "the disk is full")
        #expect(await Self.nextSaved(&secondPushes) == failed)
        #expect(rig.contents(file) == "a")

        // A holder opening now hears of it with the buffer.
        let late = try await rig.open(file)
        #expect(late.opened.buffer?.savedRevision == 0)
        #expect(late.opened.buffer?.saveFailure == "the disk is full")

        failing.turnOff()
        _ = try await rig.edit(second, base: 1, [TextOp(offset: 2, length: 0, text: "c")])
        await rig.passDebounce()
        let landed = await Self.nextSaved(&firstPushes)
        #expect(landed?.revision == 2)
        #expect(landed?.failure == nil)
        #expect(await Self.nextSaved(&secondPushes) == landed)
        #expect(rig.contents(file) == "abc")
    }

    @Test func aFailedWriteIsRewrittenEvenWhenTheTextWentBackToTheFile() async throws {
        let failing = Failing()
        let rig = try Rig(writer: Self.flakyWriter(failing))
        defer { rig.temp.remove() }
        let file = try rig.write("a.txt", "a")
        let hold = try await rig.open(file)
        var pushes = try #require(hold.pushes).makeAsyncIterator()
        _ = try await rig.edit(hold, base: 0, [TextOp(offset: 1, length: 0, text: "b")])
        await rig.passDebounce()
        #expect(await Self.nextSaved(&pushes)?.failure == "the disk is full")

        // Undone back to the file's text: the failed write may have cut the file short, so it is written again.
        failing.turnOff()
        _ = try await rig.edit(hold, base: 1, [TextOp(offset: 1, length: 1, text: "")])
        await rig.passDebounce()
        let landed = await Self.nextSaved(&pushes)
        #expect(landed?.revision == 2)
        #expect(landed?.failure == nil)
        #expect(rig.contents(file) == "a")
    }

    /// A failed write is retried on its own (`retryAfterFailure`): space freed with nobody typing still lands.
    @Test func aFailedWriteIsRetriedWithoutAnotherEdit() async throws {
        let failing = Failing()
        let rig = try Rig(writer: Self.flakyWriter(failing))
        defer { rig.temp.remove() }
        let file = try rig.write("a.txt", "a")
        let hold = try await rig.open(file)
        var pushes = try #require(hold.pushes).makeAsyncIterator()
        _ = try await rig.edit(hold, base: 0, [TextOp(offset: 1, length: 0, text: "b")])
        await rig.passDebounce()
        #expect(await Self.nextSaved(&pushes)?.failure == "the disk is full")

        failing.turnOff()
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: EditorBuffers.retryAfterFailure)
        let landed = await Self.nextSaved(&pushes)
        #expect(landed?.revision == 1)
        #expect(landed?.failure == nil)
        #expect(rig.contents(file) == "ab")
    }

    /// #1225: the bytes landed but the stat after them failed. Reported saved, and the daemon's own write is never merged
    /// back as an outside change (`a` -> `abb`); the next save re-reads the stamp and still lands.
    @Test func aWriteWhoseFinalStatFailsIsSavedAndNeverMergedBack() async throws {
        let rig = try Rig(writer: { url, text, bom, expected in
            EditorDisk.write(url, text: text, bom: bom, expected: expected) { _, _ in
                errno = EIO
                return -1
            }
        })
        defer { rig.temp.remove() }
        let file = try rig.write("a.txt", "a")
        let hold = try await rig.open(file)
        let bufferID = try #require(hold.opened.buffer?.bufferID)
        var pushes = try #require(hold.pushes).makeAsyncIterator()
        _ = try await rig.edit(hold, base: 0, [TextOp(offset: 1, length: 0, text: "b")])
        await rig.passDebounce()
        let saved = await Self.nextSaved(&pushes)
        #expect(saved?.revision == 1)
        #expect(saved?.failure == nil)
        #expect(rig.contents(file) == "ab")

        // The FSEvent for its own write: nothing to merge.
        await rig.editors.checkDisk(bufferID: bufferID)
        #expect(await rig.editors.text(of: bufferID) == "ab")

        _ = try await rig.edit(hold, base: 1, [TextOp(offset: 2, length: 0, text: "c")])
        await rig.passDebounce()
        #expect(await pollUntil { rig.contents(file) == "abc" })
        #expect(await rig.editors.text(of: bufferID) == "abc")
    }

    @Test func aMergedDiskChangeWithNothingUnsavedIsOnDisk() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let file = try rig.write("a.txt", "a")
        let hold = try await rig.open(file)
        let bufferID = try #require(hold.opened.buffer?.bufferID)
        var pushes = try #require(hold.pushes).makeAsyncIterator()

        try rig.write("a.txt", "from elsewhere")
        await rig.editors.checkDisk(bufferID: bufferID)
        let saved = await Self.nextSaved(&pushes)
        #expect(saved?.revision == 1)
        #expect(saved?.failure == nil)
    }

    @Test func failureReasonsAreWorded() {
        #expect(EditorDisk.failureReason(ENOSPC) == "the disk is full")
        #expect(EditorDisk.failureReason(EDQUOT) == "the disk is full")
        #expect(EditorDisk.failureReason(EIO) == "the disk reported an error")
        #expect(EditorDisk.failureReason(ENXIO) == "the volume is gone")
        #expect(EditorDisk.failureReason(ENODEV) == "the volume is gone")
        #expect(EditorDisk.failureReason(ESTALE) == "the volume is gone")
        // Anything else: the system's own words, lower-cased.
        #expect(EditorDisk.failureReason(EFBIG) == String(cString: strerror(EFBIG)).lowercased())
    }
}
