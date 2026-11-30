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

/// #907: the daemon's sweep knows each project's agents (`AttachmentService.make`), so only a pending directory no agent has goes.
@Suite(.timeLimit(.minutes(1))) struct PendingAttachmentSweepDaemonTests {
    @Test func startSweepsAnOldPendingDirectoryButKeepsAnAgentsAndAYoungOne() async throws {
        let setup = try AgentDaemon()
        defer { setup.temp.remove() }
        let host = HostID(rawValue: "local")
        let store = AttachmentStore(paths: setup.paths, host: host)
        let project = ProjectID(host: host, local: "p")
        try FileManager.default.createDirectory(at: setup.paths.projectDirectory(project), withIntermediateDirectories: true)
        // A stored project: a folder no project row names is swept whole at load (#1001).
        try StateRows.seed(setup.paths, projects: [Project(id: project, name: "p", path: "/x/p", isGitRepository: false)])
        func stage(_ local: String, age: TimeInterval) async throws -> AttachmentLocation {
            let location = try store.location(project: project, agent: AgentID(host: host, local: local))
            let upload = try store.makeUploadFile(in: location)
            try Data(local.utf8).write(to: upload)
            _ = try await store.commit(upload: upload, in: location, id: AttachmentID(hashing: Data(local.utf8)), name: "f", mimeType: "x/y", kind: .file, size: Int64(local.utf8.count))
            for name in try FileManager.default.contentsOfDirectory(atPath: location.directory.path) + [""] {
                let url = location.directory.appending(path: name)
                try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: url.path)
            }
            return location
        }
        let old = try await stage("6f9619ff-8b86-d011-b42d-00c04fc964ff", age: 2 * 24 * 3600)
        let young = try await stage("0a1b2c3d-0000-4000-8000-000000000001", age: 60)
        let daemon = try await setup.start()
        #expect(!FileManager.default.fileExists(atPath: old.directory.path))
        #expect(FileManager.default.fileExists(atPath: young.directory.path))
        await daemon.stop()
    }
}
