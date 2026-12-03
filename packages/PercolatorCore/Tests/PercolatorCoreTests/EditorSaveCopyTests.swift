import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `editor.saveCopy` over the server (#1175): the held buffer's text written to a new workspace file; an existing path
/// refused unless replaced; nothing written outside the workspace or through a symlink; a connection without the hold
/// refused.
@Suite(.timeLimit(.minutes(1))) struct EditorSaveCopyTests {
    private typealias Rig = EditorServerTests.Rig

    /// A connection holding `n.txt` (read-only on disk, BOM + CRLF), with its buffer.
    private struct Held {
        var client: EnvelopeClient
        let buffer: EditorBuffer
        let opened: EditorOpened
    }

    private static func response(_ id: UInt64, from client: inout EnvelopeClient) async throws -> Response? {
        while let envelope = try await client.next() {
            if case .response(id, let response) = envelope { return response }
        }
        return nil
    }

    private static let original = Data([0xEF, 0xBB, 0xBF] + Array("one\r\ntwo\r\n".utf8))

    private static func hold(_ rig: Rig) async throws -> Held? {
        let file = rig.f.repo.appending(path: "n.txt")
        try original.write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path(percentEncoded: false))
        var client = try await EnvelopeClient.connect(to: rig.socket)
        try await client.send(1, .editorOpen(EditorOpenParams(sessionID: rig.session.id, path: "n.txt")))
        guard case .editorOpened(let opened)? = try await response(1, from: &client), let buffer = opened.buffer else { return nil }
        return Held(client: client, buffer: buffer, opened: opened)
    }

    private static func saveCopy(_ held: inout Held, _ rig: Rig, id: UInt64, path: String, replace: Bool = false) async throws -> Response? {
        try await held.client.send(id, .editorSaveCopy(EditorSaveCopyParams(
            sessionID: rig.session.id, bufferID: held.buffer.bufferID, path: path, replace: replace
        )))
        return try await response(id, from: &held.client)
    }

    private static func failure(_ response: Response?) -> ProtocolError? {
        if case .failure(let error)? = response { error } else { nil }
    }

    @Test func aReadOnlyFilesCopyIsWrittenAsANewFileWithItsBOMAndLineEndings() async throws {
        let rig = try await Rig.make()
        defer { Task { await rig.remove() } }
        guard var held = try await Self.hold(rig) else { Issue.record("expected a buffer"); return }
        defer { held.client.connection.cancel() }
        #expect(held.opened.reason == .noWritePermission)

        try FileManager.default.createDirectory(at: rig.f.repo.appending(path: "docs"), withIntermediateDirectories: false)
        guard case .accepted? = try await Self.saveCopy(&held, rig, id: 2, path: "docs/copy.txt") else { Issue.record("expected accepted"); return }
        let copy = rig.f.repo.appending(path: "docs/copy.txt")
        #expect(try Data(contentsOf: copy) == Self.original)
        // A new file the person can edit: owner-writable, whatever the original's mode.
        let mode = try #require(try FileManager.default.attributesOfItem(atPath: copy.path(percentEncoded: false))[.posixPermissions] as? Int)
        #expect(mode & 0o200 != 0)
        // The original is untouched.
        #expect(try Data(contentsOf: rig.f.repo.appending(path: "n.txt")) == Self.original)
    }

    @Test func anExistingPathIsRefusedUntilReplaceIsConfirmed() async throws {
        let rig = try await Rig.make()
        defer { Task { await rig.remove() } }
        guard var held = try await Self.hold(rig) else { Issue.record("expected a buffer"); return }
        defer { held.client.connection.cancel() }
        let existing = rig.f.repo.appending(path: "taken.txt")
        try Data("a much longer earlier text than the copy".utf8).write(to: existing)

        let refused = Self.failure(try await Self.saveCopy(&held, rig, id: 2, path: "taken.txt"))
        #expect(refused?.code == .fileExists)
        #expect(try String(contentsOf: existing, encoding: .utf8) == "a much longer earlier text than the copy")

        guard case .accepted? = try await Self.saveCopy(&held, rig, id: 3, path: "taken.txt", replace: true) else {
            Issue.record("expected accepted"); return
        }
        #expect(try Data(contentsOf: existing) == Self.original)
    }

    @Test func destinationsOutsideTheWorkspaceAreRefusedAndNothingIsWritten() async throws {
        let rig = try await Rig.make()
        defer { Task { await rig.remove() } }
        guard var held = try await Self.hold(rig) else { Issue.record("expected a buffer"); return }
        defer { held.client.connection.cancel() }
        let outside = rig.f.temp.url.appending(path: "outside")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: rig.f.repo.appending(path: "escape"), withDestinationURL: outside)

        var id: UInt64 = 2
        for path in ["../outside/a.txt", outside.appending(path: "b.txt").path(percentEncoded: false), "~/c.txt", "escape/d.txt"] {
            let refused = Self.failure(try await Self.saveCopy(&held, rig, id: id, path: path, replace: true))
            #expect(refused?.code == .outsideWorkspace, "\(path)")
            id += 1
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path(percentEncoded: false)).isEmpty)
    }

    @Test func aSymlinkFolderMissingParentOrEmptyNameIsRefused() async throws {
        let rig = try await Rig.make()
        defer { Task { await rig.remove() } }
        guard var held = try await Self.hold(rig) else { Issue.record("expected a buffer"); return }
        defer { held.client.connection.cancel() }
        let target = rig.f.repo.appending(path: "target.txt")
        try Data("kept".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: rig.f.repo.appending(path: "link.txt"), withDestinationURL: target)
        try FileManager.default.createDirectory(at: rig.f.repo.appending(path: "folder"), withIntermediateDirectories: false)

        #expect(Self.failure(try await Self.saveCopy(&held, rig, id: 2, path: "link.txt"))?.code == .fileExists)
        #expect(Self.failure(try await Self.saveCopy(&held, rig, id: 3, path: "link.txt", replace: true))?.code == .invalidRequest)
        #expect(try String(contentsOf: target, encoding: .utf8) == "kept")
        #expect(Self.failure(try await Self.saveCopy(&held, rig, id: 4, path: "folder", replace: true))?.code == .invalidRequest)
        #expect(Self.failure(try await Self.saveCopy(&held, rig, id: 5, path: "missing/a.txt"))?.code == .notFound)
        #expect(Self.failure(try await Self.saveCopy(&held, rig, id: 6, path: ""))?.code == .invalidRequest)
        // A NUL would end the C path early: `target.txt\0x` must never replace `target.txt`.
        #expect(Self.failure(try await Self.saveCopy(&held, rig, id: 7, path: "target.txt\0x", replace: true))?.code == .invalidRequest)
        #expect(try String(contentsOf: target, encoding: .utf8) == "kept")
    }

    @Test func aConnectionNotHoldingTheBufferIsRefused() async throws {
        let rig = try await Rig.make()
        defer { Task { await rig.remove() } }
        guard let held = try await Self.hold(rig) else { Issue.record("expected a buffer"); return }
        defer { held.client.connection.cancel() }
        var other = try await EnvelopeClient.connect(to: rig.socket)
        defer { other.connection.cancel() }
        try await other.send(1, .editorSaveCopy(EditorSaveCopyParams(sessionID: rig.session.id, bufferID: held.buffer.bufferID, path: "x.txt")))
        #expect(Self.failure(try await Self.response(1, from: &other))?.code == .notFound)
        #expect(!FileManager.default.fileExists(atPath: rig.f.repo.appending(path: "x.txt").path(percentEncoded: false)))
    }

    @Test func onlyTheHolderGetsTheCopySourceAndItKeepsTheBOM() async throws {
        let rig = try EditorBuffersTests.Rig()
        defer { rig.temp.remove() }
        let file = try rig.write("a.txt", bytes: EditorDisk.bom + Array("x\r\n".utf8))
        let hold = try await rig.open(file)
        let bufferID = try #require(hold.opened.buffer?.bufferID)
        let holder = try #require(hold.holder)
        let mine = EditorBufferTarget(sessionID: EditorBuffersTests.session, bufferID: bufferID)
        let source = try await rig.editors.copySource(mine, holder: holder)
        #expect(source.text == "x\r\n" && source.bom)
        for (target, holder) in [
            (mine, holder + 1),
            (EditorBufferTarget(sessionID: SessionID(host: HostID(rawValue: "h"), local: "other"), bufferID: bufferID), holder),
            (EditorBufferTarget(sessionID: EditorBuffersTests.session, bufferID: "gone"), holder),
        ] {
            await #expect(throws: ProtocolError(code: .notFound, message: "This file isn't open for editing")) {
                try await rig.editors.copySource(target, holder: holder)
            }
        }
        try await rig.close(hold)
    }

    /// A FIFO with a reader opens for writing: the regular-file check after the open refuses it, nothing is written.
    @Test func replacingANonRegularFileIsRefused() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fifo = temp.url.appending(path: "pipe")
        #expect(mkfifo(fifo.path(percentEncoded: false), 0o644) == 0)
        let reader = open(fifo.path(percentEncoded: false), O_RDONLY | O_NONBLOCK)
        #expect(reader >= 0)
        defer { close(reader) }
        #expect(throws: ProtocolError(code: .invalidRequest, message: "Only a regular file can be replaced")) {
            try EditorDisk.writeCopy(fifo, text: "x", bom: false, replace: true, path: "pipe")
        }
        var byte: UInt8 = 0
        #expect(read(reader, &byte, 1) <= 0)
    }

    @Test func aServiceWithoutEditingRefusesTheCopy() async {
        let session = SessionID(host: HostID(rawValue: "t"), local: "s")
        await #expect(throws: ProtocolError.self) {
            try await HeldFiles().editorSaveCopy(EditorSaveCopyParams(sessionID: session, bufferID: "b", path: "a"), holder: 1)
        }
    }
}
