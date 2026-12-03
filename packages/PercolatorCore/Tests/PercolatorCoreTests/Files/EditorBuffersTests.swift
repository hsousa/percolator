import Darwin
import Foundation
import Synchronization
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// Daemon-owned editor buffers (#1168, ADR 0038): shared buffers, OT, autosave in place, external-change merge.
@Suite(.timeLimit(.minutes(1))) struct EditorBuffersTests {
    static let session = SessionID(host: HostID(rawValue: "h"), local: "s")

    struct Rig {
        let temp: TempDir
        let root: URL
        let clock = ManualClock()
        /// The follower's coalesce clock.
        let followClock = ManualClock()
        let watching = FakeWatching()
        let editors: EditorBuffers

        init(
            beforeSave: (@Sendable () async -> Void)? = nil,
            writer: @escaping @Sendable (URL, String, Bool, String?) -> EditorDisk.Written = { EditorDisk.write($0, text: $1, bom: $2, expected: $3) }
        ) throws {
            temp = try TempDir()
            root = temp.url.canonicalized
            editors = EditorBuffers(
                clock: clock, followers: FileFollowers(watching: watching, clock: followClock), writer: writer, beforeSave: beforeSave
            )
        }

        @discardableResult
        func write(_ name: String, _ text: String) throws -> URL { try write(name, bytes: Array(text.utf8)) }

        @discardableResult
        func write(_ name: String, bytes: [UInt8]) throws -> URL {
            let url = root.appending(path: name)
            try Data(bytes).write(to: url)
            return url
        }

        func open(_ url: URL, inside: Bool = true, unlock: Bool = false) async throws -> EditorHold {
            try await editors.open(session: EditorBuffersTests.session, url: url, path: url.lastPathComponent, inside: inside, unlock: unlock)
        }

        func edit(_ hold: EditorHold, base: Int, _ ops: [TextOp]) async throws -> Int {
            let buffer = try #require(hold.opened.buffer)
            let params = EditorEditParams(
                sessionID: EditorBuffersTests.session, bufferID: buffer.bufferID, epoch: buffer.epoch, baseRevision: base, ops: ops
            )
            return try await editors.edit(params, holder: try #require(hold.holder))
        }

        func close(_ hold: EditorHold) async throws {
            let buffer = try #require(hold.opened.buffer)
            await editors.close(EditorBufferTarget(sessionID: EditorBuffersTests.session, bufferID: buffer.bufferID), holder: try #require(hold.holder))
        }

        func contents(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

        /// Lets the debounce pass (one autosave sleeping on the clock).
        func passDebounce() async {
            await clock.waitForSleepers(1)
            clock.advance(by: EditorBuffers.debounce)
        }
    }

    /// The next `state` push, skipping ops and save outcomes (their order around it isn't the point).
    private static func nextState(_ pushes: inout AsyncStream<EditorPush>.Iterator) async -> EditorState? {
        while let push = await pushes.next() {
            if case .state(let state) = push { return state }
        }
        return nil
    }

    private static func code(_ work: () async throws -> some Any) async -> ProtocolError.Code? {
        do {
            _ = try await work()
            return nil
        } catch let error as ProtocolError {
            return error.code
        } catch {
            return nil
        }
    }

    // MARK: Writes in place

    @Test func aSaveKeepsBothHardLinksOnTheSameInode() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let file = try rig.write("a.txt", "one")
        let link = rig.root.appending(path: "b.txt")
        #expect(Darwin.link(file.path, link.path) == 0)
        var before = stat()
        #expect(stat(file.path, &before) == 0)

        let hold = try await rig.open(file)
        _ = try await rig.edit(hold, base: 0, [TextOp(offset: 3, length: 0, text: " two")])
        try await rig.close(hold)

        #expect(rig.contents(file) == "one two")
        #expect(rig.contents(link) == "one two")
        var after = stat(), linked = stat()
        #expect(stat(file.path, &after) == 0)
        #expect(stat(link.path, &linked) == 0)
        #expect(after.st_ino == before.st_ino)
        #expect(linked.st_ino == before.st_ino)
        #expect(after.st_nlink == 2)
    }

    @Test func aSaveKeepsExtendedAttributesOwnerAndMode() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let file = try rig.write("a.txt", "one")
        let value = Array("tagged".utf8)
        #expect(setxattr(file.path, "dev.percolator.test", value, value.count, 0, 0) == 0)
        #expect(chmod(file.path, 0o640) == 0)
        var before = stat()
        #expect(stat(file.path, &before) == 0)

        let hold = try await rig.open(file)
        _ = try await rig.edit(hold, base: 0, [TextOp(offset: 0, length: 3, text: "ONE")])
        try await rig.close(hold)

        #expect(rig.contents(file) == "ONE")
        var read = [UInt8](repeating: 0, count: 32)
        let count = getxattr(file.path, "dev.percolator.test", &read, read.count, 0, 0)
        #expect(count == value.count)
        #expect(Array(read.prefix(max(count, 0))) == value)
        var after = stat()
        #expect(stat(file.path, &after) == 0)
        #expect(after.st_mode & 0o7777 == 0o640)
        #expect(after.st_uid == before.st_uid)
        #expect(after.st_gid == before.st_gid)
    }

    @Test func crlfMixedEndingsAndABOMRoundTripByteExact() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let body = Array("one\r\ntwo\nthree\r\nfour\r\n".utf8)
        let file = try rig.write("a.txt", bytes: EditorDisk.bom + body)

        let hold = try await rig.open(file)
        let buffer = try #require(hold.opened.buffer)
        #expect(buffer.bom == true)
        #expect(buffer.text == "one\r\ntwo\nthree\r\nfour\r\n")
        #expect(buffer.lineEnding == .crlf)
        // "two" -> "TWO" (offset 5).
        _ = try await rig.edit(hold, base: 0, [TextOp(offset: 5, length: 3, text: "TWO")])
        try await rig.close(hold)

        let saved = try [UInt8](Data(contentsOf: file))
        #expect(saved == EditorDisk.bom + Array("one\r\nTWO\nthree\r\nfour\r\n".utf8))
    }

    @Test func theDominantLineEndingIsReported() {
        #expect(EditorDisk.dominantLineEnding("") == .lf)
        #expect(EditorDisk.dominantLineEnding("a\r\nb\r\nc\n") == .crlf)
        #expect(EditorDisk.dominantLineEnding("a\nb\nc\r\n") == .lf)
        #expect(EditorDisk.dominantLineEnding("a\rb\rc\n") == .cr)
        #expect(EditorDisk.dominantLineEnding("a\r\nb\n") == .lf)
    }

    // MARK: What can't be edited

    @Test func aSymlinkFIFODeviceAndFolderAreRefusedWithoutBlocking() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let target = try rig.write("target.txt", "x")
        let link = rig.root.appending(path: "link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let fifo = rig.root.appending(path: "pipe")
        #expect(mkfifo(fifo.path, 0o644) == 0)
        let folder = rig.root.appending(path: "dir")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        #expect(await Self.code { try await rig.open(link) } == .notFound)
        #expect(await Self.code { try await rig.open(fifo) } == .invalidRequest)
        #expect(await Self.code { try await rig.open(URL(filePath: "/dev/null"), inside: false) } == .invalidRequest)
        #expect(await Self.code { try await rig.open(folder) } == .invalidRequest)
        #expect(await Self.code { try await rig.open(rig.root.appending(path: "missing.txt")) } == .notFound)
        #expect(await rig.editors.bufferCount == 0)
    }

    @Test func aLargeBinaryOrNonUTF8FileStaysAReadOnlyPreview() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let large = try rig.write("large.txt", bytes: [UInt8](repeating: 0x61, count: EditorLimits.maxBytes + 1))
        let binary = try rig.write("binary.bin", bytes: [0x61, 0x00, 0x62])
        let latin = try rig.write("latin.txt", bytes: [0x63, 0x61, 0x66, 0xE9])
        let exact = try rig.write("exact.txt", bytes: EditorDisk.bom + [UInt8](repeating: 0x61, count: EditorLimits.maxBytes))

        for (url, reason) in [(large, EditorReadOnlyReason.tooLarge), (binary, .binary), (latin, .notUTF8)] {
            let hold = try await rig.open(url)
            #expect(hold.opened == EditorOpened(editable: false, reason: reason, buffer: nil))
            #expect(hold.holder == nil)
            #expect(hold.pushes == nil)
        }
        #expect(await rig.editors.bufferCount == 0)
        // At the limit (the BOM doesn't count) it is a buffer.
        let hold = try await rig.open(exact)
        #expect(hold.opened.editable)
        #expect(hold.opened.buffer?.text.utf8.count == EditorLimits.maxBytes)
    }

    @Test func aFileWithoutWritePermissionFollowsButRefusesEdits() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let file = try rig.write("a.txt", "one")
        #expect(chmod(file.path, 0o444) == 0)
        defer { _ = chmod(file.path, 0o644) }

        let hold = try await rig.open(file)
        #expect(!hold.opened.editable)
        #expect(hold.opened.reason == .noWritePermission)
        #expect(hold.opened.buffer?.text == "one")
        #expect(await Self.code { try await rig.edit(hold, base: 0, [TextOp(offset: 0, length: 0, text: "x")]) } == .invalidRequest)
    }

    @Test func outsideTheWorkspaceIsReadOnlyUntilUnlockedForEveryHolder() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let file = try rig.write("a.txt", "one")

        let first = try await rig.open(file, inside: false)
        #expect(!first.opened.editable)
        #expect(first.opened.reason == .outsideWorkspace)
        #expect(await Self.code { try await rig.edit(first, base: 0, [TextOp(offset: 0, length: 0, text: "x")]) } == .invalidRequest)

        let second = try await rig.open(file, inside: false, unlock: true)
        #expect(second.opened.editable)
        #expect(second.opened.buffer?.bufferID == first.opened.buffer?.bufferID)
        var pushes = try #require(first.pushes).makeAsyncIterator()
        guard case .state(let state)? = await pushes.next() else { Issue.record("expected a state push"); return }
        #expect(state.editable)
        #expect(state.reason == nil)
        #expect(try await rig.edit(first, base: 0, [TextOp(offset: 0, length: 0, text: "x")]) == 1)
    }

    // MARK: Shared buffers

    @Test func twoHoldersEditingConcurrentlyConvergeAndBothSeeEveryRevision() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let file = try rig.write("a.txt", "abc")
        let a = try await rig.open(file)
        let b = try await rig.open(file)
        #expect(a.opened.buffer?.bufferID == b.opened.buffer?.bufferID)
        #expect(a.opened.buffer?.author != b.opened.buffer?.author)
        #expect(await rig.editors.bufferCount == 1)

        // Both typed against revision 0.
        #expect(try await rig.edit(a, base: 0, [TextOp(offset: 0, length: 0, text: "X")]) == 1)
        #expect(try await rig.edit(b, base: 0, [TextOp(offset: 3, length: 0, text: "Y")]) == 2)

        for hold in [a, b] {
            var text = try #require(hold.opened.buffer?.text)
            var pushes = try #require(hold.pushes).makeAsyncIterator()
            for expected in 1 ... 2 {
                guard case .ops(let ops)? = await pushes.next() else { Issue.record("expected ops"); return }
                #expect(ops.revision == expected)
                text = try TextOT.apply(ops.ops, to: text)
            }
            #expect(text == "XabcY")
        }
        #expect(await rig.editors.text(of: try #require(a.opened.buffer?.bufferID)) == "XabcY")
    }

    @Test func anEditFromAnotherEpochOrNonHolderIsNotFoundAndBadOpsAreRefused() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let file = try rig.write("a.txt", "a\r\nb")
        let hold = try await rig.open(file)
        let buffer = try #require(hold.opened.buffer)
        let holder = try #require(hold.holder)

        let wrongEpoch = EditorEditParams(sessionID: Self.session, bufferID: buffer.bufferID, epoch: "old", baseRevision: 0, ops: [])
        #expect(await Self.code { try await rig.editors.edit(wrongEpoch, holder: holder) } == .notFound)
        let good = EditorEditParams(sessionID: Self.session, bufferID: buffer.bufferID, epoch: buffer.epoch, baseRevision: 0, ops: [])
        #expect(await Self.code { try await rig.editors.edit(good, holder: holder + 99) } == .notFound)
        // Past the text, inside a CRLF, ahead of the buffer.
        #expect(await Self.code { try await rig.edit(hold, base: 0, [TextOp(offset: 9, length: 0, text: "x")]) } == .invalidRequest)
        #expect(await Self.code { try await rig.edit(hold, base: 0, [TextOp(offset: 2, length: 0, text: "x")]) } == .invalidRequest)
        #expect(await Self.code { try await rig.edit(hold, base: 5, [TextOp(offset: 0, length: 0, text: "x")]) } == .invalidRequest)
        // Growing past the limit.
        let huge = String(repeating: "z", count: EditorLimits.maxBytes)
        #expect(await Self.code { try await rig.edit(hold, base: 0, [TextOp(offset: 0, length: 0, text: huge)]) } == .invalidRequest)
        #expect(await rig.editors.text(of: buffer.bufferID) == "a\r\nb")
    }

    @Test func anEditBasedBeforeTheKeptHistoryMustReopen() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let file = try rig.write("a.txt", "")
        let hold = try await rig.open(file)
        for revision in 0 ..< EditorBuffers.maxHistory + 1 {
            _ = try await rig.edit(hold, base: revision, [TextOp(offset: 0, length: 0, text: "x")])
        }
        #expect(await Self.code { try await rig.edit(hold, base: 0, [TextOp(offset: 0, length: 0, text: "y")]) } == .notFound)
        #expect(try await rig.edit(hold, base: 1, [TextOp(offset: 0, length: 0, text: "y")]) == EditorBuffers.maxHistory + 2)
    }

    // MARK: Autosave

    @Test func autosaveWritesOneDebounceAfterTheLastEdit() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let file = try rig.write("a.txt", "a")
        let hold = try await rig.open(file)

        _ = try await rig.edit(hold, base: 0, [TextOp(offset: 1, length: 0, text: "b")])
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: .milliseconds(900))
        // A second edit restarts the debounce.
        _ = try await rig.edit(hold, base: 1, [TextOp(offset: 2, length: 0, text: "c")])
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: .milliseconds(900))
        #expect(rig.contents(file) == "a")
        rig.clock.advance(by: .milliseconds(100))
        #expect(await pollUntil { rig.contents(file) == "abc" })
        #expect(await pollUntil { await !rig.editors.isSaving })
    }

    @Test func closeAndShutdownFlushAtOnceAndTheLastCloseDropsTheBuffer() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let file = try rig.write("a.txt", "a")
        let other = try rig.write("b.txt", "b")
        let first = try await rig.open(file)
        let second = try await rig.open(file)
        let held = try await rig.open(other)

        _ = try await rig.edit(first, base: 0, [TextOp(offset: 1, length: 0, text: "1")])
        try await rig.close(first)
        // Another holder keeps it: not dropped (the close of a non-last holder needn't write).
        #expect(await rig.editors.bufferCount == 2)
        try await rig.close(second)
        #expect(rig.contents(file) == "a1")
        #expect(await rig.editors.bufferCount == 1)

        _ = try await rig.edit(held, base: 0, [TextOp(offset: 0, length: 1, text: "B")])
        await rig.editors.shutdown()
        #expect(rig.contents(other) == "B")
        #expect(await rig.editors.bufferCount == 0)
        var pushes = try #require(held.pushes).makeAsyncIterator()
        _ = await pushes.next() // its own ops
        guard case .saved? = await pushes.next() else { Issue.record("expected the save outcome (#1204)"); return }
        guard case .state(let state)? = await pushes.next() else { Issue.record("expected the closing state"); return }
        #expect(state.closed == true)
        #expect(await pushes.next() == nil)
        #expect(await Self.code { try await rig.open(file) } == .internalError)
    }

    @Test func aBufferOnlyEverReceivingDiskChangesNeverWrites() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let file = try rig.write("a.txt", "a")
        let hold = try await rig.open(file)
        let bufferID = try #require(hold.opened.buffer?.bufferID)
        try Data("ab".utf8).write(to: file)
        var before = stat()
        #expect(stat(file.path, &before) == 0)

        await rig.editors.checkDisk(bufferID: bufferID)
        var pushes = try #require(hold.pushes).makeAsyncIterator()
        guard case .ops(let ops)? = await pushes.next() else { Issue.record("expected disk ops"); return }
        #expect(ops.author == .disk)
        #expect(ops.revision == 1)
        #expect(!(await rig.editors.isAutosavePending))
        try await rig.close(hold)
        var after = stat()
        #expect(stat(file.path, &after) == 0)
        #expect(after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec)
        #expect(after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec)
    }

    // MARK: External changes

    @Test func anExternalWriteMergesWithUnsavedEditsAndAutosaveWritesTheMerge() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let file = try rig.write("a.txt", "a\nb\nc\n")
        let hold = try await rig.open(file)
        let bufferID = try #require(hold.opened.buffer?.bufferID)

        _ = try await rig.edit(hold, base: 0, [TextOp(offset: 0, length: 1, text: "A")])
        try Data("a\nb\nC\n".utf8).write(to: file)
        await rig.editors.checkDisk(bufferID: bufferID)
        #expect(await rig.editors.text(of: bufferID) == "A\nb\nC\n")

        var pushes = try #require(hold.pushes).makeAsyncIterator()
        var text = try #require(hold.opened.buffer?.text)
        for _ in 1 ... 2 {
            guard case .ops(let ops)? = await pushes.next() else { Issue.record("expected ops"); return }
            text = try TextOT.apply(ops.ops, to: text)
        }
        #expect(text == "A\nb\nC\n")
        await rig.passDebounce()
        #expect(await pollUntil { rig.contents(file) == "A\nb\nC\n" })
    }

    @Test func aSaveFindingTheFileChangedMergesFirstInsteadOfOverwriting() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let file = try rig.write("a.txt", "a\nb\nc\n")
        let hold = try await rig.open(file)
        _ = try await rig.edit(hold, base: 0, [TextOp(offset: 0, length: 1, text: "A")])
        // Changed behind the follower's back (it hasn't reported yet): the flush must not clobber it.
        try Data("a\nb\nc\nd\n".utf8).write(to: file)
        try await rig.close(hold)
        #expect(rig.contents(file) == "A\nb\nc\nd\n")
    }

    @Test func theFollowerFeedsExternalChanges() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let file = try rig.write("a.txt", "a")
        let hold = try await rig.open(file)
        let bufferID = try #require(hold.opened.buffer?.bufferID)
        #expect(await pollUntil { rig.watching.started == 1 })
        try Data("ab".utf8).write(to: file)
        rig.watching.fire(path: file.path)
        await rig.followClock.waitForSleepers(1)
        rig.followClock.advance(by: .milliseconds(200))
        #expect(await pollUntil { await rig.editors.text(of: bufferID) == "ab" })
    }

    @Test func aDeletedFileTurnsReadOnlyAndIsNeverRecreated() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let file = try rig.write("a.txt", "a")
        let hold = try await rig.open(file)
        let bufferID = try #require(hold.opened.buffer?.bufferID)
        _ = try await rig.edit(hold, base: 0, [TextOp(offset: 1, length: 0, text: "b")])
        try FileManager.default.removeItem(at: file)
        await rig.editors.checkDisk(bufferID: bufferID)

        var pushes = try #require(hold.pushes).makeAsyncIterator()
        _ = await pushes.next() // its own ops
        guard case .state(let state)? = await pushes.next() else { Issue.record("expected a state push"); return }
        #expect(!state.editable)
        #expect(state.reason == .deleted)
        #expect(await Self.code { try await rig.edit(hold, base: 1, [TextOp(offset: 0, length: 0, text: "x")]) } == .invalidRequest)
        try await rig.close(hold)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func aHolderFallingTooFarBehindIsDroppedAndTheBufferStillLetGo() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let file = try rig.write("a.txt", "a")
        // Never reads its pushes.
        let hold = try await rig.open(file)
        for revision in 0 ... EditorBuffers.maxQueuedPushes {
            _ = try await rig.edit(hold, base: revision, [TextOp(offset: 0, length: 0, text: "x")])
        }
        #expect(await pollUntil { await rig.editors.bufferCount == 0 })
        #expect(rig.contents(file) == String(repeating: "x", count: EditorBuffers.maxQueuedPushes + 1) + "a")
        var received = 0
        for await push in try #require(hold.pushes) {
            if case .ops = push { received += 1 }
        }
        #expect(received == EditorBuffers.maxQueuedPushes)
    }

    @Test func anAutosaveFindingTheFileGoneOrUnwritableTurnsReadOnly() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let gone = try rig.write("gone.txt", "a")
        let locked = try rig.write("locked.txt", "b")
        let goneHold = try await rig.open(gone)
        let lockedHold = try await rig.open(locked)

        _ = try await rig.edit(goneHold, base: 0, [TextOp(offset: 1, length: 0, text: "!")])
        try FileManager.default.removeItem(at: gone)
        await rig.passDebounce()
        var gonePushes = try #require(goneHold.pushes).makeAsyncIterator()
        guard let goneState = await Self.nextState(&gonePushes) else { Issue.record("expected a state push"); return }
        #expect(goneState.reason == .deleted, "\(goneState)")
        #expect(!FileManager.default.fileExists(atPath: gone.path))

        // The gone buffer left nothing sleeping: the next debounce is the locked buffer's own (#1226).
        #expect(await pollUntil { await rig.editors.queuedIO == 0 })
        #expect(rig.clock.sleeperCount == 0)
        _ = try await rig.edit(lockedHold, base: 0, [TextOp(offset: 1, length: 0, text: "!")])
        #expect(chmod(locked.path, 0o444) == 0)
        defer { _ = chmod(locked.path, 0o644) }
        await rig.passDebounce()
        var lockedPushes = try #require(lockedHold.pushes).makeAsyncIterator()
        guard let lockedState = await Self.nextState(&lockedPushes) else { Issue.record("expected a state push"); return }
        #expect(lockedState.reason == .noWritePermission)
        #expect(rig.contents(locked) == "b")
    }

    /// #1226: a disk read already queued when the autosave fired (its flush waiting behind the read) must not schedule
    /// another autosave: the queued flush writes the text. A stray sleeper also made `passDebounce` advance the wrong one.
    @Test func aDiskReadAheadOfAQueuedFlushSchedulesNoSecondAutosave() async throws {
        let gate = Gate()
        let rig = try Rig(beforeSave: { await gate.wait() })
        defer { rig.temp.remove() }
        let file = try rig.write("a.txt", "a")
        let hold = try await rig.open(file)
        let bufferID = try #require(hold.opened.buffer?.bufferID)
        // The open's catch-up read is done: no other read lands below.
        #expect(await pollUntil { await rig.editors.diskReads == 1 })

        _ = try await rig.edit(hold, base: 0, [TextOp(offset: 1, length: 0, text: "b")])
        await rig.passDebounce()
        #expect(await pollUntil { gate.entered == 1 })
        _ = try await rig.edit(hold, base: 1, [TextOp(offset: 2, length: 0, text: "c")])
        let reading = Task { await rig.editors.checkDisk(bufferID: bufferID) }
        #expect(await pollUntil { await rig.editors.queuedIO == 2 })
        // The second autosave fires: its flush queues behind the read.
        await rig.passDebounce()
        #expect(await pollUntil { await rig.editors.queuedIO == 3 })

        gate.open()
        await reading.value
        #expect(await pollUntil { await rig.editors.queuedIO == 0 })
        #expect(rig.contents(file) == "abc")
        #expect(!(await rig.editors.isAutosavePending))
        #expect(rig.clock.sleeperCount == 0)
    }

    @Test func aFileTurningBinaryIsReadOnlyAndAnUnreadableOneChangesNothing() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let file = try rig.write("a.txt", "a")
        let hold = try await rig.open(file)
        let bufferID = try #require(hold.opened.buffer?.bufferID)

        #expect(chmod(file.path, 0o000) == 0)
        await rig.editors.checkDisk(bufferID: bufferID)
        #expect(chmod(file.path, 0o644) == 0)
        #expect(await rig.editors.text(of: bufferID) == "a")
        #expect(try await rig.edit(hold, base: 0, [TextOp(offset: 1, length: 0, text: "b")]) == 1)

        try Data([0x61, 0x00]).write(to: file)
        await rig.editors.checkDisk(bufferID: bufferID)
        var pushes = try #require(hold.pushes).makeAsyncIterator()
        _ = await pushes.next()
        guard case .state(let state)? = await pushes.next() else { Issue.record("expected a state push"); return }
        #expect(state.reason == .binary)
        #expect(await Self.code { try await rig.edit(hold, base: 1, [TextOp(offset: 0, length: 0, text: "x")]) } == .invalidRequest)
    }

    @Test func onlyAPermissionErrorMakesAFileUnwritable() {
        #expect(!EditorDisk.isWritable(accessResult: -1, errno: EACCES))
        #expect(!EditorDisk.isWritable(accessResult: -1, errno: EPERM))
        #expect(!EditorDisk.isWritable(accessResult: -1, errno: EROFS))
        // Deleted between the read and the check: the next check says `deleted`, never "no permission".
        #expect(EditorDisk.isWritable(accessResult: -1, errno: ENOENT))
        #expect(EditorDisk.isWritable(accessResult: 0, errno: 0))
    }

    @Test func aWriteNeverCreatesOrFollowsAndReportsDenial() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        #expect(EditorDisk.write(rig.root.appending(path: "missing.txt"), text: "x", bom: false, expected: nil) == .gone)
        #expect(!FileManager.default.fileExists(atPath: rig.root.appending(path: "missing.txt").path))
        let fifo = rig.root.appending(path: "pipe")
        #expect(mkfifo(fifo.path, 0o644) == 0)
        #expect(EditorDisk.write(fifo, text: "x", bom: false, expected: nil) == .gone)
        let locked = try rig.write("locked.txt", "b")
        #expect(chmod(locked.path, 0o444) == 0)
        defer { _ = chmod(locked.path, 0o644) }
        #expect(EditorDisk.write(locked, text: "x", bom: false, expected: nil) == .denied)
    }

    @Test func anEditArrivingDuringTheFinalFlushIsRefusedNotLost() async throws {
        let gate = Gate()
        let rig = try Rig(beforeSave: { await gate.wait() })
        defer { rig.temp.remove() }
        let file = try rig.write("a.txt", "a")
        let hold = try await rig.open(file)
        _ = try await rig.edit(hold, base: 0, [TextOp(offset: 1, length: 0, text: "b")])

        let ending = Task { await rig.editors.end(session: Self.session) }
        #expect(await pollUntil { gate.entered == 1 })
        // The flush already took "ab": a later edit would never reach disk, so it is refused (the client reopens).
        #expect(await Self.code { try await rig.edit(hold, base: 1, [TextOp(offset: 2, length: 0, text: "c")]) } == .notFound)
        gate.open()
        await ending.value
        #expect(rig.contents(file) == "ab")
    }

    @Test func aFailedPartialWriteIsNeverMergedAndTheNextSaveRewritesIt() async throws {
        let failures = Mutex(1)
        let rig = try Rig(writer: { url, text, bom, expected in
            guard failures.withLock({ count in defer { count = max(0, count - 1) }; return count > 0 }) else {
                return EditorDisk.write(url, text: text, bom: bom, expected: expected)
            }
            // Out of space halfway: the new head over the old tail, no truncation.
            let handle = try? FileHandle(forWritingTo: url)
            try? handle?.write(contentsOf: Data(text.utf8.prefix(3)))
            try? handle?.close()
            var info = stat()
            _ = stat(url.path, &info)
            return .failed(ENOSPC, stamp: FileReader.stamp(info))
        })
        defer { rig.temp.remove() }
        let file = try rig.write("a.txt", "abcdef")
        let hold = try await rig.open(file)
        let bufferID = try #require(hold.opened.buffer?.bufferID)
        _ = try await rig.edit(hold, base: 0, [TextOp(offset: 0, length: 6, text: "XYZW")])
        await rig.passDebounce()
        #expect(await pollUntil { rig.contents(file) == "XYZdef" })
        #expect(await pollUntil { await !rig.editors.isSaving })

        await rig.editors.checkDisk(bufferID: bufferID)
        #expect(await rig.editors.text(of: bufferID) == "XYZW")
        try await rig.close(hold)
        #expect(rig.contents(file) == "XYZW")
    }

    @Test func aCloseFromAHolderAlreadyLetGoWaitsForTheFlush() async throws {
        let gate = Gate()
        let rig = try Rig(beforeSave: { await gate.wait() })
        defer { rig.temp.remove() }
        let file = try rig.write("a.txt", "a")
        let hold = try await rig.open(file)
        let buffer = try #require(hold.opened.buffer)
        _ = try await rig.edit(hold, base: 0, [TextOp(offset: 0, length: 1, text: "Q")])

        // The stream ending (overflow, connection gone) let go of it first; the client's close comes after.
        let releasing = Task { await rig.editors.release(holder: try #require(hold.holder)) }
        #expect(await pollUntil { gate.entered == 1 })
        let closed = Mutex(false)
        let closing = Task {
            await rig.editors.close(EditorBufferTarget(sessionID: Self.session, bufferID: buffer.bufferID), holder: 0)
            closed.withLock { $0 = true }
        }
        #expect(await staysFalse(for: .milliseconds(100)) { closed.withLock { $0 } })
        gate.open()
        await closing.value
        #expect(rig.contents(file) == "Q")
        _ = await releasing.result
    }

    // MARK: Session end

    @Test func anEndedSessionFlushesAndClosesItsBuffers() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let file = try rig.write("a.txt", "a")
        let hold = try await rig.open(file)
        _ = try await rig.edit(hold, base: 0, [TextOp(offset: 0, length: 1, text: "Z")])
        #expect(await rig.editors.sessions() == [Self.session])

        await rig.editors.end(session: Self.session)
        #expect(rig.contents(file) == "Z")
        #expect(await rig.editors.bufferCount == 0)
        #expect(await rig.editors.sessions().isEmpty)
        var pushes = try #require(hold.pushes).makeAsyncIterator()
        _ = await pushes.next()
        guard case .saved? = await pushes.next() else { Issue.record("expected the save outcome (#1204)"); return }
        guard case .state(let state)? = await pushes.next() else { Issue.record("expected the closing state"); return }
        #expect(state.closed == true)
    }

    @Test func aReleasedHoldDropsTheBufferAfterItsFlush() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let file = try rig.write("a.txt", "a")
        let hold = try await rig.open(file)
        _ = try await rig.edit(hold, base: 0, [TextOp(offset: 0, length: 1, text: "Q")])
        // The client's stream ending (its connection gone) lets go of the hold.
        await rig.editors.release(holder: try #require(hold.holder))
        #expect(await pollUntil { await rig.editors.bufferCount == 0 })
        #expect(rig.contents(file) == "Q")
    }
}
