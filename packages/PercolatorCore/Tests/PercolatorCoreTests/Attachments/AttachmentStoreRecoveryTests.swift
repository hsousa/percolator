import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Index loss, write failures, multi-project sweeps and the index cache (`AttachmentStoreTests` has the basics).
@Suite(.timeLimit(.minutes(1))) struct AttachmentStoreRecoveryTests {
    typealias Rig = AttachmentStoreTests.Rig
    static let host = AttachmentStoreTests.host

    static func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    static func setMode(_ mode: Int, _ url: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
    }

    /// Fills the stored index with `bytes` so it can't be read back.
    static func corrupt(_ rig: Rig, with bytes: Data = Data("{not json".utf8)) throws {
        try bytes.write(to: AttachmentStoreTests.indexURL(rig))
    }

    @Test func sweepOverACorruptIndexKeepsEveryFileAndRebuildsTheIndex() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let sent = try await rig.put(Data("sent".utf8), name: "sent.txt")
        let unsent = try await rig.put(Data("unsent".utf8), name: "unsent.txt")
        try await rig.store.markSent([sent.id], in: rig.location)
        try Self.corrupt(rig)
        rig.clock.advance(30 * 24 * 3600)
        await rig.store.sweep()
        #expect(Self.exists(try #require(await rig.store.fileURL(sent.id, in: rig.location))))
        #expect(Self.exists(try #require(await rig.store.fileURL(unsent.id, in: rig.location))))
        let rebuilt = await rig.store.index(in: rig.location)
        #expect(rebuilt[sent.id] == sent)
        #expect(rebuilt[unsent.id]?.name == "unsent.txt")
        #expect(rebuilt[unsent.id]?.mimeType == "text/plain")
        #expect(rebuilt[unsent.id]?.size == unsent.size)
        // The bad file is kept aside and the rebuilt index is on disk (a second sweep, even later, still keeps it all).
        #expect(try Data(contentsOf: rig.location.directory.appending(path: "index.json.corrupt")) == Data("{not json".utf8))
        rig.clock.advance(30 * 24 * 3600)
        await rig.store.sweep()
        #expect(await rig.store.index(in: rig.location).count == 2)
    }

    @Test func anOversizedIndexIsRecoveredLikeACorruptOne() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let info = try await rig.put(Data("keep".utf8), name: "keep.txt")
        // Valid JSON, but past the 4 MiB read limit.
        let padding = String(repeating: " ", count: AttachmentIndex.maxReadBytes + 1)
        try Self.corrupt(rig, with: Data("[\(padding)]".utf8))
        rig.clock.advance(30 * 24 * 3600)
        await rig.store.sweep()
        #expect(await rig.store.index(in: rig.location)[info.id]?.name == "keep.txt")
        #expect(Self.exists(try #require(await rig.store.fileURL(info.id, in: rig.location))))
        // A newer bad index replaces the older `.corrupt`.
        try Self.corrupt(rig, with: Data("again".utf8))
        _ = await rig.store.index(in: rig.location)
        #expect(try Data(contentsOf: rig.location.directory.appending(path: "index.json.corrupt")) == Data("again".utf8))
    }

    @Test func recoveryIgnoresHostileNamesAndGuessesTheKind() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let png = AttachmentFileTests.png()
        let image = AttachmentID(hashing: png)
        let directory = rig.location.directory.appending(path: image.rawValue)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try png.write(to: directory.appending(path: "pic.png"))
        let stray = rig.location.directory.appending(path: "not-an-id")
        try FileManager.default.createDirectory(at: stray, withIntermediateDirectories: true)
        try Self.corrupt(rig)
        let index = await rig.store.index(in: rig.location)
        #expect(index.count == 1)
        #expect(index[image]?.kind == .image)
        #expect(index[image]?.mimeType == "image/png")
        #expect(index[image]?.size == Int64(png.count))
    }

    @Test func aMissingIndexWithFilesOnDiskIsRebuiltAndNothingIsSwept() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let info = try await rig.put(Data("lost".utf8), name: "lost.txt")
        try FileManager.default.removeItem(at: AttachmentStoreTests.indexURL(rig))
        rig.clock.advance(30 * 24 * 3600)
        await rig.store.sweep()
        #expect(Self.exists(try #require(await rig.store.fileURL(info.id, in: rig.location))))
        #expect(await rig.store.index(in: rig.location)[info.id]?.name == "lost.txt")
        #expect(Self.exists(AttachmentStoreTests.indexURL(rig)))
        #expect(!Self.exists(rig.location.directory.appending(path: "index.json.corrupt")))
        rig.clock.advance(30 * 24 * 3600)
        await rig.store.sweep()
        #expect(await rig.store.index(in: rig.location).count == 1)
    }

    @Test func aMissingIndexWithNoFilesStaysEmptyAndWritesNothing() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try FileManager.default.createDirectory(at: rig.location.directory, withIntermediateDirectories: true)
        #expect(await rig.store.index(in: rig.location).isEmpty)
        await rig.store.sweep()
        #expect(!Self.exists(AttachmentStoreTests.indexURL(rig)))
    }

    @Test func recoverySkipsUnsanitisedNamesAndSymlinksAndTakesTheFirstSortedValidName() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let manager = FileManager.default
        func directory(_ seed: String) throws -> (AttachmentID, URL) {
            let id = AttachmentID(hashing: Data(seed.utf8))
            let url = rig.location.directory.appending(path: id.rawValue)
            try manager.createDirectory(at: url, withIntermediateDirectories: true)
            return (id, url)
        }
        let (unsanitisedID, unsanitised) = try directory("unsanitised")
        try Data("x".utf8).write(to: unsanitised.appending(path: ".hidden"))
        let (manyID, many) = try directory("many")
        for name in ["b.txt", ".dot", "a.txt", "c.txt"] { try Data("m".utf8).write(to: many.appending(path: name)) }
        let (linkID, link) = try directory("link")
        let target = rig.temp.url.appending(path: "target.txt")
        try Data("t".utf8).write(to: target)
        try manager.createSymbolicLink(at: link.appending(path: "link.txt"), withDestinationURL: target)
        try Self.corrupt(rig)
        let index = await rig.store.index(in: rig.location)
        #expect(index[unsanitisedID] == nil)
        #expect(index[linkID] == nil)
        #expect(index[manyID]?.name == "a.txt")
        #expect(index.count == 1)
    }

    @Test func orphanDirectoriesAreKeptUntilTheyAreOlderThanTheUnsentWindow() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        _ = try await rig.put(Data("x".utf8))
        let young = rig.location.directory.appending(path: AttachmentID(hashing: Data("young".utf8)).rawValue)
        let old = rig.location.directory.appending(path: AttachmentID(hashing: Data("old".utf8)).rawValue)
        for directory in [young, old] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data("o".utf8).write(to: directory.appending(path: "o.txt"))
        }
        try AttachmentStoreTests.backdate(young, by: 6 * 24 * 3600, from: rig.clock.now)
        try AttachmentStoreTests.backdate(old, by: 8 * 24 * 3600, from: rig.clock.now)
        await rig.store.sweep()
        #expect(Self.exists(young))
        #expect(!Self.exists(old))
    }

    @Test func aCommitIntoACorruptIndexDoesNotOrphanTheExistingFiles() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let first = try await rig.put(Data("first".utf8), name: "first.txt")
        try Self.corrupt(rig)
        let second = try await rig.put(Data("second".utf8), name: "second.txt")
        let index = await rig.store.index(in: rig.location)
        #expect(Set(index.keys) == [first.id, second.id])
        rig.clock.advance(30 * 24 * 3600)
        await rig.store.sweep()
        #expect(Self.exists(try #require(await rig.store.fileURL(first.id, in: rig.location))))
    }

    @Test func markSentThrowsWhenTheIndexCantBeWritten() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let info = try await rig.put(Data("s".utf8))
        try Self.setMode(0o500, rig.location.directory)
        defer { try? Self.setMode(0o700, rig.location.directory) }
        await #expect(throws: (any Error).self) { try await rig.store.markSent([info.id], in: rig.location) }
        try Self.setMode(0o700, rig.location.directory)
        // Nothing was recorded: it still ages out.
        rig.clock.advance(8 * 24 * 3600)
        await rig.store.sweep()
        #expect(await rig.store.info(info.id, in: rig.location) == nil)
    }

    @Test func aCommitThatCantMoveTheUploadLeavesNoEntryAndNoUpload() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let before = try await rig.put(Data("before".utf8), name: "before.txt")
        let upload = try rig.store.makeUploadFile(in: rig.location)
        try Data("new".utf8).write(to: upload)
        try Self.setMode(0o500, rig.location.directory) // no `<sha>` directory can be made
        defer { try? Self.setMode(0o700, rig.location.directory) }
        await #expect(throws: (any Error).self) {
            try await rig.store.commit(upload: upload, in: rig.location, id: AttachmentID(hashing: Data("new".utf8)), name: "new.txt",
                                       mimeType: "text/plain", kind: .file, size: 3)
        }
        try Self.setMode(0o700, rig.location.directory)
        #expect(!Self.exists(upload))
        #expect(await rig.store.index(in: rig.location) == [before.id: before])
    }

    @Test func aCommitWhoseIndexWriteFailsRollsTheStoredFileBack() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let before = try await rig.put(Data("before".utf8), name: "before.txt")
        let id = AttachmentID(hashing: Data("new".utf8))
        let shaDirectory = rig.location.directory.appending(path: id.rawValue)
        // A pre-existing `<sha>` directory lets the move succeed while the read-only parent fails the index write.
        try FileManager.default.createDirectory(at: shaDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let upload = try rig.store.makeUploadFile(in: rig.location)
        try Data("new".utf8).write(to: upload)
        try Self.setMode(0o500, rig.location.directory)
        defer { try? Self.setMode(0o700, rig.location.directory) }
        await #expect(throws: (any Error).self) {
            try await rig.store.commit(upload: upload, in: rig.location, id: id, name: "new.txt", mimeType: "text/plain", kind: .file, size: 3)
        }
        try Self.setMode(0o700, rig.location.directory)
        #expect(!Self.exists(upload))
        #expect(!Self.exists(shaDirectory.appending(path: "new.txt")))
        #expect(await rig.store.index(in: rig.location) == [before.id: before])
    }

    @Test func sweepAndClearUploadsCoverEveryProjectAndAgentButSkipUnsafeNames() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let manager = FileManager.default
        let locations = try [("p", "a"), ("p", "b"), ("q", "a")].map { project, agent in
            try rig.makeProject(ProjectID(host: Self.host, local: project))
            return try rig.store.location(project: ProjectID(host: Self.host, local: project), agent: AgentID(host: Self.host, local: agent))
        }
        var old: [(AttachmentLocation, AttachmentID)] = []
        var partials: [URL] = []
        for (index, location) in locations.enumerated() {
            let data = Data("old\(index)".utf8)
            let upload = try rig.store.makeUploadFile(in: location)
            try data.write(to: upload)
            let info = try await rig.store.commit(upload: upload, in: location, id: AttachmentID(hashing: data), name: "f.txt", mimeType: "text/plain", kind: .file, size: Int64(data.count))
            old.append((location, info.id))
            partials.append(try rig.store.makeUploadFile(in: location))
        }
        // Unsafe names: a hidden project and an agent directory with a space.
        let hidden = rig.paths.projectsRoot.appending(path: ".hidden/attachments/a/.uploads/x")
        let spaced = rig.paths.projectsRoot.appending(path: "p/attachments/bad name/.uploads/x")
        let hiddenOrphan = rig.paths.projectsRoot.appending(path: ".hidden/attachments/a/\(AttachmentID(hashing: Data("h".utf8)).rawValue)/h.txt")
        for url in [hidden, spaced, hiddenOrphan] {
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("z".utf8).write(to: url)
        }
        try AttachmentStoreTests.backdate(hiddenOrphan.deletingLastPathComponent(), by: 30 * 24 * 3600, from: rig.clock.now)
        await rig.store.clearUploads()
        for partial in partials { #expect(!Self.exists(partial)) }
        #expect(Self.exists(hidden))
        #expect(Self.exists(spaced))
        rig.clock.advance(8 * 24 * 3600)
        await rig.store.sweep()
        for (location, id) in old { #expect(await rig.store.info(id, in: location) == nil) }
        #expect(Self.exists(hiddenOrphan))
    }

    @Test func aDuplicateIdInTheIndexKeepsTheFirstEntry() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let kept = try await rig.put(Data("dup".utf8), name: "first.txt")
        let url = AttachmentStoreTests.indexURL(rig)
        var entries = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]])
        var second = try #require(entries.first)
        second["name"] = "second.txt"
        entries.append(second)
        try JSONSerialization.data(withJSONObject: entries).write(to: url)
        #expect(await rig.store.index(in: rig.location) == [kept.id: kept])
        #expect(await rig.store.fileURL(kept.id, in: rig.location)?.lastPathComponent == "first.txt")
    }

    @Test func aFileDeletedUnderneathDropsItsEntryEvenWhenTheIndexIsCached() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let info = try await rig.put(Data("gone".utf8), name: "gone.txt")
        #expect(await rig.store.info(info.id, in: rig.location) == info) // populates the cache
        try FileManager.default.removeItem(at: rig.location.directory.appending(path: info.id.rawValue))
        #expect(await rig.store.info(info.id, in: rig.location) == nil)
        #expect(await rig.store.fileURL(info.id, in: rig.location) == nil)
        #expect(await rig.store.index(in: rig.location).isEmpty)
        let error = await #expect(throws: ProtocolError.self) {
            try await rig.store.resolve([PromptAttachment(number: 1, id: info.id)], in: rig.location)
        }
        #expect(error?.code == .attachmentNotFound)
        // The next write drops the stale line.
        let other = try await rig.put(Data("other".utf8), name: "other.txt")
        let lines = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: AttachmentStoreTests.indexURL(rig))) as? [[String: Any]])
        #expect(lines.compactMap { $0["id"] as? String } == [other.id.rawValue])
    }

    @Test func aCachedIndexSeesAnEditMadeBehindItsBack() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let info = try await rig.put(Data("cached".utf8), name: "cached.txt")
        #expect(await rig.store.info(info.id, in: rig.location) == info)
        try Data("[]".utf8).write(to: AttachmentStoreTests.indexURL(rig))
        #expect(await rig.store.info(info.id, in: rig.location) == nil)
    }
}
