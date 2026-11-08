import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct AttachmentIngestTests {
    static let host = HostID(rawValue: "h")
    static let project = ProjectID(host: host, local: "p")
    static let session = SessionID(host: host, local: "s")

    private func service(_ temp: TempDir) throws -> AttachmentService {
        let paths = PercolatorPaths(root: temp.url)
        try FileManager.default.createDirectory(at: paths.projectDirectory(Self.project), withIntermediateDirectories: true)
        return AttachmentService(store: AttachmentStore(paths: paths, host: Self.host), locate: { _ in (Self.project, Self.session) })
    }

    @Test func ingestCommitsAReadableEntryWithPrivatePermissions() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let service = try service(temp)
        let agent = AgentID(host: Self.host, local: "a")
        let png = AttachmentFileTests.png()
        let info = try await service.ingest(data: png, name: "Simulator 2026-11-04 at 10.00.00.png", mimeType: "image/png", agent: agent)
        let id = info.id
        #expect(id == AttachmentID(hashing: png))
        #expect(info.kind == .image && info.size == Int64(png.count) && info.mimeType == "image/png")
        let read = try await service.read(AttachmentReadParams(agentID: agent, id: id))
        #expect(read.data == png)
        #expect(read.info.name == "Simulator 2026-11-04 at 10.00.00.png")
        #expect(read.info.kind == .image)
        #expect(read.info.size == Int64(png.count))
        let location = try service.store.location(project: Self.project, agent: agent)
        let file = try #require(await service.store.fileURL(id, in: location))
        #expect(try AttachmentStoreTests.mode(file) == 0o600)
        #expect(try FileManager.default.contentsOfDirectory(atPath: location.uploads.path).isEmpty)
    }

    @Test func ingestingTheSameBytesTwiceDedups() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let service = try service(temp)
        let agent = AgentID(host: Self.host, local: "a")
        let png = AttachmentFileTests.png()
        let first = try await service.ingest(data: png, name: "one.png", mimeType: "image/png", agent: agent).id
        let second = try await service.ingest(data: png, name: "two.png", mimeType: "image/png", agent: agent).id
        #expect(first == second)
        let location = try service.store.location(project: Self.project, agent: agent)
        let index = await service.store.index(in: location)
        #expect(index.count == 1)
        #expect(index[first]?.name == "one.png")
    }

    @Test func ingestRefusesAnUnsafeAgentId() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let service = try service(temp)
        let bad = AgentID(host: Self.host, local: "../escape")
        await #expect(throws: ProtocolError.self) {
            _ = try await service.ingest(data: Data([1]), name: "x.png", mimeType: "image/png", agent: bad)
        }
        let attachments = PercolatorPaths(root: temp.url).projectDirectory(Self.project).appending(path: "attachments")
        #expect(!FileManager.default.fileExists(atPath: attachments.path))
    }

    @Test func failedCommitLeavesNoTempFile() async throws {
        let temp = try TempDir()
        let service = try service(temp)
        let agent = AgentID(host: Self.host, local: "a")
        let location = try service.store.location(project: Self.project, agent: agent)
        let staged = try service.store.makeUploadFile(in: location) // creates the agent dir and .uploads
        try FileManager.default.removeItem(at: staged)
        // Read-only agent dir: staging in .uploads works, creating the <sha> dir in commit does not.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: location.directory.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: location.directory.path)
            temp.remove()
        }
        await #expect(throws: (any Error).self) {
            _ = try await service.ingest(data: AttachmentFileTests.png(), name: "x.png", mimeType: "image/png", agent: agent)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: location.uploads.path).isEmpty)
    }

    @Test func failedWriteLeavesNoTempFileAndPropagates() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        struct WriteFailed: Error {}
        var service = try service(temp)
        service.writeStaged = { _, _ in throw WriteFailed() }
        let agent = AgentID(host: Self.host, local: "a")
        let location = try service.store.location(project: Self.project, agent: agent)
        await #expect(throws: WriteFailed.self) {
            _ = try await service.ingest(data: AttachmentFileTests.png(), name: "x.png", mimeType: "image/png", agent: agent)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: location.uploads.path).isEmpty)
        #expect(await service.store.index(in: location).isEmpty)
    }
}
