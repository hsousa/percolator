import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct AttachmentStoreTests {
    static let host = HostID(rawValue: "h")
    static let project = ProjectID(host: host, local: "p")
    static let agent = AgentID(host: host, local: "a")

    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var value = Date(timeIntervalSince1970: 1_000_000)
        var now: Date { lock.withLock { value } }
        func advance(_ seconds: TimeInterval) { lock.withLock { value += seconds } }
    }

    final class Queued: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Set<AttachmentID>? = []
        var ids: Set<AttachmentID>? { lock.withLock { value } }
        func set(_ ids: Set<AttachmentID>?) { lock.withLock { value = ids } }
    }

    struct Rig {
        let temp: TempDir
        let paths: PercolatorPaths
        let clock = Clock()
        let queued = Queued()
        let store: AttachmentStore
        let location: AttachmentLocation

        init() throws {
            temp = try TempDir()
            paths = PercolatorPaths(root: temp.url)
            let clock = self.clock
            let queued = self.queued
            store = AttachmentStore(paths: paths, host: AttachmentStoreTests.host, now: { clock.now }, queued: { _ in queued.ids })
            location = try store.location(project: AttachmentStoreTests.project, agent: AttachmentStoreTests.agent)
            try makeProject(AttachmentStoreTests.project)
        }

        /// The project's directory, as `StateStore` makes it: the store creates `attachments/` only below an existing one.
        func makeProject(_ project: ProjectID) throws {
            try FileManager.default.createDirectory(at: paths.projectDirectory(project), withIntermediateDirectories: true)
        }

        /// Stages `data` as an upload and commits it, as `attachment.finish` does.
        func put(_ data: Data, name: String = "a.txt", kind: AttachmentKind = .file) async throws -> AttachmentInfo {
            let upload = try store.makeUploadFile(in: location)
            try data.write(to: upload)
            return try await store.commit(upload: upload, in: location, id: AttachmentID(hashing: data), name: name,
                                          mimeType: "text/plain", kind: kind, size: Int64(data.count))
        }
    }

    static func mode(_ url: URL) throws -> Int {
        (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    static func backdate(_ url: URL, by seconds: TimeInterval, from now: Date) throws {
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-seconds)], ofItemAtPath: url.path)
    }

    static func indexURL(_ rig: Rig) -> URL { rig.location.directory.appending(path: "index.json") }

    @Test func commitStoresUnderShaAndSanitisedNamePrivately() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let info = try await rig.put(Data("hi".utf8), name: "../notes.txt")
        #expect(info.name == "notes.txt")
        let file = try #require(await rig.store.fileURL(info.id, in: rig.location))
        #expect(file.path.hasSuffix("projects/p/attachments/a/\(info.id.rawValue)/notes.txt"))
        #expect(try Self.mode(file) == 0o600)
        #expect(try Self.mode(rig.location.directory) == 0o700)
        #expect(try Self.mode(file.deletingLastPathComponent()) == 0o700)
        // The temp upload is gone.
        #expect(try FileManager.default.contentsOfDirectory(atPath: rig.location.uploads.path).isEmpty)
    }

    @Test func theSameBytesAgainKeepOneCopyTheFirstNameAndRefreshUploadedAt() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let first = try await rig.put(Data("same".utf8), name: "first.txt")
        rig.clock.advance(6 * 24 * 3600)
        let second = try await rig.put(Data("same".utf8), name: "second.txt")
        #expect(second == first)
        let dir = rig.location.directory.appending(path: first.id.rawValue)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["first.txt"])
        // Refreshed: 2 more days is 8 since the first upload but 2 since the second, so the sweep keeps it.
        rig.clock.advance(2 * 24 * 3600)
        await rig.store.sweep()
        #expect(await rig.store.info(first.id, in: rig.location) == first)
    }

    @Test func unknownIdsFailResolveWithAttachmentNotFoundNamingTheId() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let known = try await rig.put(Data("k".utf8))
        let unknown = AttachmentID(hashing: Data("u".utf8))
        let resolved = try await rig.store.resolve([PromptAttachment(number: 2, id: known.id)], in: rig.location)
        #expect(resolved.map(\.number) == [2])
        #expect(resolved.first?.path.lastPathComponent == "a.txt")
        let error = await #expect(throws: ProtocolError.self) {
            try await rig.store.resolve([PromptAttachment(number: 1, id: known.id), PromptAttachment(number: 2, id: unknown)], in: rig.location)
        }
        #expect(error?.code == .attachmentNotFound)
        #expect(error?.message.contains(unknown.rawValue) == true)
    }

    @Test func markSentPersistsAcrossARestart() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let info = try await rig.put(Data("s".utf8))
        try await rig.store.markSent([info.id], in: rig.location)
        let reopened = AttachmentStore(paths: rig.paths, host: Self.host, now: { rig.clock.now })
        rig.clock.advance(30 * 24 * 3600)
        await reopened.sweep()
        #expect(await reopened.info(info.id, in: rig.location) == info)
    }

    @Test func sweepRemovesOldUnsentButKeepsSentQueuedAndFresh() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let old = try await rig.put(Data("old".utf8))
        let sent = try await rig.put(Data("sent".utf8))
        let queued = try await rig.put(Data("queued".utf8))
        try await rig.store.markSent([sent.id], in: rig.location)
        rig.queued.set([queued.id])
        rig.clock.advance(7 * 24 * 3600 + 1)
        let fresh = try await rig.put(Data("fresh".utf8))
        await rig.store.sweep()
        #expect(await rig.store.info(old.id, in: rig.location) == nil)
        #expect(!FileManager.default.fileExists(atPath: rig.location.directory.appending(path: old.id.rawValue).path))
        #expect(await rig.store.info(sent.id, in: rig.location) == sent)
        #expect(await rig.store.info(queued.id, in: rig.location) == queued)
        #expect(await rig.store.info(fresh.id, in: rig.location) == fresh)
    }

    @Test func sweepKeepsEveryUnsentFileOfAnAgentWhoseQueueCannotBeRead() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let old = try await rig.put(Data("old".utf8))
        rig.queued.set(nil)
        rig.clock.advance(7 * 24 * 3600 + 1)
        await rig.store.sweep()
        #expect(await rig.store.info(old.id, in: rig.location) == old)
    }

    @Test func sweepDeletesDirectoriesTheIndexDoesNotName() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        _ = try await rig.put(Data("x".utf8))
        let orphan = rig.location.directory.appending(path: AttachmentID(hashing: Data("o".utf8)).rawValue)
        try FileManager.default.createDirectory(at: orphan, withIntermediateDirectories: true)
        try Data("o".utf8).write(to: orphan.appending(path: "o.txt"))
        try Self.backdate(orphan, by: 8 * 24 * 3600, from: rig.clock.now)
        await rig.store.sweep()
        #expect(!FileManager.default.fileExists(atPath: orphan.path))
    }

    @Test func clearUploadsRemovesPartialUploadsOfEveryAgent() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let partial = try rig.store.makeUploadFile(in: rig.location)
        let other = try rig.store.location(project: Self.project, agent: AgentID(host: Self.host, local: "b"))
        let partial2 = try rig.store.makeUploadFile(in: other)
        await rig.store.clearUploads()
        #expect(!FileManager.default.fileExists(atPath: partial.path))
        #expect(!FileManager.default.fileExists(atPath: partial2.path))
    }

    @Test func clearUploadsRemovesConversionTempsInShaDirectoriesOnly() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let info = try await rig.put(Data("hi".utf8))
        let stored = try #require(await rig.store.fileURL(info.id, in: rig.location))
        let directory = stored.deletingLastPathComponent()
        let temps = ["..converted-v1.png.\(UUID().uuidString).tmp", "..converted.png.\(UUID().uuidString).tmp"].map { directory.appending(path: $0) }
        let keep = directory.appending(path: ImageNormalizer.convertedName)
        for url in temps + [keep] { try Data("x".utf8).write(to: url) }
        await rig.store.clearUploads()
        for url in temps { #expect(!FileManager.default.fileExists(atPath: url.path)) }
        #expect(FileManager.default.fileExists(atPath: keep.path))
        #expect(FileManager.default.fileExists(atPath: stored.path))
    }

    @Test func aCorruptIndexReadsAsEmptyAndTheNextCommitRewritesIt() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try FileManager.default.createDirectory(at: rig.location.directory, withIntermediateDirectories: true)
        try Data("{not json".utf8).write(to: rig.location.directory.appending(path: "index.json"))
        #expect(await rig.store.index(in: rig.location).isEmpty)
        let info = try await rig.put(Data("y".utf8))
        #expect(await rig.store.index(in: rig.location) == [info.id: info])
    }

    @Test func hostileAndStaleIndexEntriesAreDropped() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let kept = try await rig.put(Data("kept".utf8), name: "kept.txt")
        let gone = try await rig.put(Data("gone".utf8), name: "gone.txt")
        try FileManager.default.removeItem(at: rig.location.directory.appending(path: gone.id.rawValue))
        let indexURL = rig.location.directory.appending(path: "index.json")
        var entries = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: indexURL)) as? [[String: Any]])
        let sha = AttachmentID(hashing: Data("evil".utf8)).rawValue
        entries.append(["id": sha, "name": "../../evil", "kind": "file", "mimeType": "x/y", "size": 1, "uploadedAt": "2026-01-01T00:00:00Z"])
        entries.append(["id": "not-an-id", "name": "n", "kind": "file", "mimeType": "x/y", "size": 1, "uploadedAt": "2026-01-01T00:00:00Z"])
        entries.append(["garbage": true])
        try JSONSerialization.data(withJSONObject: entries).write(to: indexURL)
        #expect(await rig.store.index(in: rig.location) == [kept.id: kept])
    }

    /// A project removed between `attachment.begin` and `finish` stays removed: the commit fails `notFound`, cleans its
    /// upload and recreates no directory; a begin after the removal is refused the same way.
    @Test func aProjectRemovedMidUploadIsNeverRecreated() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let upload = try rig.store.makeUploadFile(in: rig.location)
        try Data("late".utf8).write(to: upload)
        let project = rig.paths.projectDirectory(Self.project)
        // Removal takes the whole project dir (the upload with it); a stray copy of the bytes elsewhere is what finish would hold.
        let held = rig.temp.url.appending(path: "held")
        try FileManager.default.moveItem(at: upload, to: held)
        try FileManager.default.removeItem(at: project)
        let error = await #expect(throws: ProtocolError.self) {
            try await rig.store.commit(upload: held, in: rig.location, id: AttachmentID(hashing: Data("late".utf8)), name: "late.txt",
                                       mimeType: "text/plain", kind: .file, size: 4)
        }
        #expect(error?.code == .notFound)
        #expect(!FileManager.default.fileExists(atPath: held.path))
        #expect(!FileManager.default.fileExists(atPath: project.path))
        let refused = #expect(throws: ProtocolError.self) { try rig.store.makeUploadFile(in: rig.location) }
        #expect(refused?.code == .notFound)
        #expect(!FileManager.default.fileExists(atPath: project.path))
    }

    @Test func anUnsafeAgentIdHasNoLocation() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        #expect(throws: ProtocolError.self) { try rig.store.location(project: Self.project, agent: AgentID(host: Self.host, local: "../x")) }
    }

    @Test func concurrentCommitsOfTheSameAgentAllLand() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let infos = try await withThrowingTaskGroup(of: AttachmentInfo.self) { group in
            for index in 0..<16 { group.addTask { try await rig.put(Data("n\(index)".utf8), name: "\(index).txt") } }
            return try await group.reduce(into: [AttachmentInfo]()) { $0.append($1) }
        }
        #expect(await rig.store.index(in: rig.location).count == 16)
        #expect(Set(infos.map(\.id)).count == 16)
    }
}
