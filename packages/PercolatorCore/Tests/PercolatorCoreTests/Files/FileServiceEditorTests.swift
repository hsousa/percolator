import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `editor.*` through `FileService` (#1168, ADR 0038): the read scope decides, outside files need the person's unlock, a
/// file whose name is a symlink is refused, an archived session ends its buffers, shutdown flushes.
@Suite(.timeLimit(.minutes(1))) struct FileServiceEditorTests {
    struct Rig {
        let f: ManagerFixture
        let service: FileService
        let outside: TempDir
        let session: Session
        let agent: AgentID
        let clock: ManualClock

        static func make(beforeSave: (@Sendable () async -> Void)? = nil) async throws -> Rig {
            let f = try await ManagerFixture.make()
            let outside = try TempDir()
            let project = try await f.manager.addProject(path: f.repo.path)
            let session = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "s", workspace: .root)).session
            let agents = f.agents
            let clock = ManualClock()
            let service = FileService(
                store: f.store, clock: clock, hub: f.hub, touched: { await agents.touchedPaths(in: $0) }, home: outside.url.path,
                followers: FileFollowers(watching: FakeWatching(), clock: ManualClock()),
                editors: EditorBuffers(
                    clock: ManualClock(), followers: FileFollowers(watching: FakeWatching(), clock: ManualClock()), beforeSave: beforeSave
                )
            )
            return Rig(f: f, service: service, outside: outside, session: session, agent: try #require(session.agents.first?.id), clock: clock)
        }

        func say(_ text: String) {
            f.agents.hub.publish(
                .assistantBlocks(AssistantBlocks(messageID: UUID().uuidString, parentToolUseID: nil, startIndex: 0, blocks: [.text(text)])), for: agent
            )
        }

        func open(_ path: String, unlock: Bool = false) async throws -> EditorHold {
            try await service.editorOpen(EditorOpenParams(sessionID: session.id, path: path, unlock: unlock))
        }

        func remove() {
            outside.remove()
            f.temp.remove()
        }
    }

    private func code(_ body: () async throws -> some Any) async -> ProtocolError.Code? {
        do {
            _ = try await body()
            return nil
        } catch {
            return (error as? ProtocolError)?.code
        }
    }

    @Test func aWorkspaceFileIsEditableHoweverItIsSpelled() async throws {
        let rig = try await Rig.make()
        defer { rig.remove() }
        try Data("hello".utf8).write(to: rig.f.repo.appending(path: "notes.txt"))

        let relative = try await rig.open("notes.txt")
        let dotted = try await rig.open("./notes.txt")
        let absolute = try await rig.open(rig.f.repo.appending(path: "notes.txt").path)
        #expect(relative.opened.editable)
        #expect(relative.opened.buffer?.text == "hello")
        #expect(dotted.opened.buffer?.bufferID == relative.opened.buffer?.bufferID)
        #expect(absolute.opened.buffer?.bufferID == relative.opened.buffer?.bufferID)
        #expect(absolute.opened.editable)
    }

    @Test func aSymlinkedFileIsRefusedEvenInsideTheWorkspace() async throws {
        let rig = try await Rig.make()
        defer { rig.remove() }
        try Data("x".utf8).write(to: rig.f.repo.appending(path: "target.txt"))
        try FileManager.default.createSymbolicLink(
            at: rig.f.repo.appending(path: "link.txt"), withDestinationURL: rig.f.repo.appending(path: "target.txt")
        )
        #expect(await code { try await rig.open("link.txt") } == .invalidRequest)
        #expect(await code { try await rig.open("target.txt") } == nil)
    }

    @Test func aSymlinkIsRefusedByAbsolutePathAndAnotherCaseOfTheNameIsNot() async throws {
        let rig = try await Rig.make()
        defer { rig.remove() }
        let target = rig.f.repo.appending(path: "Target.txt")
        try Data("x".utf8).write(to: target)
        let link = rig.f.repo.appending(path: "link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        do {
            _ = try await rig.open(link.path)
            Issue.record("expected a refusal")
        } catch let error as ProtocolError {
            #expect(error.code == .invalidRequest)
            #expect(error.message.contains("symlink"))
        }
        // Default APFS ignores case: the same file under another case is no symlink.
        guard FileManager.default.fileExists(atPath: rig.f.repo.appending(path: "target.txt").path) else { return }
        let other = try await rig.open("target.txt")
        #expect(other.opened.editable)
        #expect(other.opened.buffer?.text == "x")
    }

    @Test func shutdownGivesUpOnAFlushStuckOnItsVolume() async throws {
        let gate = Gate()
        let rig = try await Rig.make(beforeSave: { await gate.wait() })
        defer { rig.remove() }
        try Data("a".utf8).write(to: rig.f.repo.appending(path: "notes.txt"))
        let hold = try await rig.open("notes.txt")
        let buffer = try #require(hold.opened.buffer)
        _ = try await rig.service.editorEdit(
            EditorEditParams(sessionID: rig.session.id, bufferID: buffer.bufferID, epoch: buffer.epoch, baseRevision: 0, ops: [
                TextOp(offset: 0, length: 0, text: "z"),
            ]), holder: try #require(hold.holder)
        )
        let stopping = Task { await rig.service.shutdown() }
        #expect(await pollUntil { gate.entered == 1 })
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: .seconds(FileService.timeoutSeconds))
        await stopping.value
        gate.open()
    }

    @Test func outsideFilesNeedTheReadScopeThenTheUnlock() async throws {
        let rig = try await Rig.make()
        defer { rig.remove() }
        let file = rig.outside.url.appending(path: "o.txt")
        try Data("out".utf8).write(to: file)
        #expect(await code { try await rig.open(file.path) } == .outsideWorkspace)

        rig.say("`\(file.path)`")
        let locked = try await rig.open(file.path)
        #expect(!locked.opened.editable)
        #expect(locked.opened.reason == .outsideWorkspace)
        let unlocked = try await rig.open(file.path, unlock: true)
        #expect(unlocked.opened.editable)
        let buffer = try #require(unlocked.opened.buffer)
        let params = EditorEditParams(sessionID: rig.session.id, bufferID: buffer.bufferID, epoch: buffer.epoch, baseRevision: 0, ops: [
            TextOp(offset: 0, length: 0, text: "!"),
        ])
        #expect(try await rig.service.editorEdit(params, holder: try #require(unlocked.holder)) == 1)
        await rig.service.editorClose(EditorBufferTarget(sessionID: rig.session.id, bufferID: buffer.bufferID), holder: try #require(locked.holder))
        await rig.service.editorClose(EditorBufferTarget(sessionID: rig.session.id, bufferID: buffer.bufferID), holder: try #require(unlocked.holder))
        #expect(try String(contentsOf: file, encoding: .utf8) == "!out")
    }

    @Test func archivingTheSessionFlushesAndEndsItsBuffers() async throws {
        let rig = try await Rig.make()
        defer { rig.remove() }
        let file = rig.f.repo.appending(path: "notes.txt")
        try Data("a".utf8).write(to: file)
        let hold = try await rig.open("notes.txt")
        let buffer = try #require(hold.opened.buffer)
        let params = EditorEditParams(sessionID: rig.session.id, bufferID: buffer.bufferID, epoch: buffer.epoch, baseRevision: 0, ops: [
            TextOp(offset: 1, length: 0, text: "b"),
        ])
        _ = try await rig.service.editorEdit(params, holder: try #require(hold.holder))

        _ = try await rig.f.manager.archiveSession(SessionArchiveParams(sessionID: rig.session.id, removeWorktree: false, force: true))
        #expect(await pollUntil { await rig.service.editors.bufferCount == 0 })
        #expect(try String(contentsOf: file, encoding: .utf8) == "ab")
        #expect(await code { try await rig.open("notes.txt") } == .invalidRequest)
    }

    @Test func shutdownFlushesBeforeItStops() async throws {
        let rig = try await Rig.make()
        defer { rig.remove() }
        let file = rig.f.repo.appending(path: "notes.txt")
        try Data("a".utf8).write(to: file)
        let hold = try await rig.open("notes.txt")
        let buffer = try #require(hold.opened.buffer)
        let params = EditorEditParams(sessionID: rig.session.id, bufferID: buffer.bufferID, epoch: buffer.epoch, baseRevision: 0, ops: [
            TextOp(offset: 0, length: 1, text: "Z"),
        ])
        _ = try await rig.service.editorEdit(params, holder: try #require(hold.holder))
        await rig.service.shutdown()
        #expect(try String(contentsOf: file, encoding: .utf8) == "Z")
        #expect(await code { try await rig.open("notes.txt") } == .internalError)
    }
}
