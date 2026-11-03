import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct AttachmentSweepDaemonTests {
    @Test func startClearsPartialUploadsAndSweepsOldUnsent() async throws {
        let setup = try AgentDaemon()
        defer { setup.temp.remove() }
        // Seeding and checks run first; the daemon is stopped (awaited) before the temp directory goes.
        // Seed before start: a partial upload and an 8-day-old unsent entry for a made-up agent of a made-up project.
        let store = AttachmentStore(paths: setup.paths, host: HostID(rawValue: "local"), now: { Date().addingTimeInterval(-8 * 24 * 3600) })
        let project = ProjectID(host: HostID(rawValue: "local"), local: "p")
        try FileManager.default.createDirectory(at: setup.paths.projectDirectory(project), withIntermediateDirectories: true)
        let location = try store.location(project: project, agent: AgentID(host: HostID(rawValue: "local"), local: "a"))
        let partial = try store.makeUploadFile(in: location)
        let upload = try store.makeUploadFile(in: location)
        try Data("old".utf8).write(to: upload)
        let old = try await store.commit(upload: upload, in: location, id: AttachmentID(hashing: Data("old".utf8)), name: "o", mimeType: "x/y", kind: .file, size: 3)
        let daemon = try await setup.start()
        #expect(!FileManager.default.fileExists(atPath: partial.path))
        #expect(await daemon.attachmentStore.info(old.id, in: location) == nil)
        await daemon.stop()
    }
}
