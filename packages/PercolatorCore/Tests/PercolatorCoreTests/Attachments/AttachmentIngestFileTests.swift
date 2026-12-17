import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// A session file committed as an attachment (#1425, a panel's `composer.insert` of a path): only a regular file, never
/// through a symlink, never over the size limit, its bytes and name as on disk.
@Suite(.timeLimit(.minutes(1))) struct AttachmentIngestFileTests {
    static let host = HostID(rawValue: "h")
    static let project = ProjectID(host: host, local: "p")
    static let session = SessionID(host: host, local: "s")
    static let agent = AgentID(host: host, local: "a")

    private func service(_ temp: TempDir) throws -> AttachmentService {
        let paths = PercolatorPaths(root: temp.url)
        try FileManager.default.createDirectory(at: paths.projectDirectory(Self.project), withIntermediateDirectories: true)
        return AttachmentService(store: AttachmentStore(paths: paths, host: Self.host), locate: { _ in (Self.project, Self.session) })
    }

    private func code(_ body: () async throws -> AttachmentInfo) async -> ProtocolError.Code? {
        do {
            _ = try await body()
            return nil
        } catch let error as ProtocolError {
            return error.code
        } catch {
            Issue.record("unexpected \(error)")
            return nil
        }
    }

    @Test func aFileIsCopiedHashedAndNamedAsOnDisk() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let service = try service(temp)
        let file = temp.url.appending(path: "notes.md")
        let bytes = Data("# Notes\n".utf8)
        try bytes.write(to: file)
        let info = try await service.ingest(file: file, agent: Self.agent)
        #expect(info.id == AttachmentID(hashing: bytes) && info.name == "notes.md" && info.size == Int64(bytes.count) && info.kind == .file)
        #expect(try await service.read(AttachmentReadParams(agentID: Self.agent, id: info.id)).data == bytes)
        let location = try service.store.location(project: Self.project, agent: Self.agent)
        #expect(try FileManager.default.contentsOfDirectory(atPath: location.uploads.path).isEmpty)
    }

    /// A file that grows after its size was checked is still cut at the limit; a staged file that can't be written fails.
    @Test func theCopyStopsAtItsLimitAndReportsAWriteFailure() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let source = temp.url.appending(path: "grown.txt")
        try Data("0123456789".utf8).write(to: source)
        let staged = temp.url.appending(path: "staged")
        FileManager.default.createFile(atPath: staged.path, contents: nil)
        let big = ProtocolError(code: .attachmentTooLarge, message: "big")
        let broke = ProtocolError(code: .internalError, message: "broke")

        let reader = try FileHandle(forReadingFrom: source)
        defer { try? reader.close() }
        #expect(throws: big) { try AttachmentService.copy(from: reader, to: staged, limit: 4, tooLarge: { big }, failed: { _ in broke }) }

        let again = try FileHandle(forReadingFrom: source)
        defer { try? again.close() }
        #expect(try AttachmentService.copy(from: again, to: staged, limit: 10, tooLarge: { big }, failed: { _ in broke }) == 10)
        #expect(try Data(contentsOf: staged) == Data("0123456789".utf8))

        let third = try FileHandle(forReadingFrom: source)
        defer { try? third.close() }
        let nowhere = temp.url.appending(path: "missing/staged")
        #expect(throws: broke) { try AttachmentService.copy(from: third, to: nowhere, limit: 10, tooLarge: { big }, failed: { _ in broke }) }
    }

    @Test func aFolderASymlinkAMissingFileAnUnreadableOneAndAnOversizedOneAreRefused() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let service = try service(temp)
        let folder = temp.url.appending(path: "dir", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(await code { try await service.ingest(file: folder, agent: Self.agent) } == .invalidRequest)

        let real = temp.url.appending(path: "real.txt")
        try Data("x".utf8).write(to: real)
        let link = temp.url.appending(path: "link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        #expect(await code { try await service.ingest(file: link, agent: Self.agent) } == .notFound)
        #expect(await code { try await service.ingest(file: temp.url.appending(path: "gone"), agent: Self.agent) } == .notFound)

        let locked = temp.url.appending(path: "locked.txt")
        try Data("x".utf8).write(to: locked)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: locked.path) }
        #expect(await code { try await service.ingest(file: locked, agent: Self.agent) } == .permissionDenied)

        // Sparse: the size is checked from fstat, before any byte is copied.
        let huge = temp.url.appending(path: "huge.bin")
        FileManager.default.createFile(atPath: huge.path, contents: nil)
        let handle = try FileHandle(forWritingTo: huge)
        try handle.truncate(atOffset: UInt64(AttachmentLimits.maxFileBytes) + 1)
        try handle.close()
        #expect(await code { try await service.ingest(file: huge, agent: Self.agent) } == .attachmentTooLarge)
    }
}
