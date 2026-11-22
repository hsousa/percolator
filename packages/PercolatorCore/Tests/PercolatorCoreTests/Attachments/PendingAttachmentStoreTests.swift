import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// #907 (ADR 0021): the store side of pending core agent attachments: move, discard and the orphan sweep.
@Suite(.timeLimit(.minutes(1))) struct PendingAttachmentStoreTests {
    static let host = HostID(rawValue: "h")
    static let project = ProjectID(host: host, local: "p")
    static let other = ProjectID(host: host, local: "q")
    static let pendingID = AgentID(host: host, local: "6f9619ff-8b86-d011-b42d-00c04fc964ff")
    static let ownedID = AgentID(host: host, local: "0a1b2c3d-0000-4000-8000-000000000001")

    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var value = Date(timeIntervalSince1970: 2_000_000)
        var now: Date { lock.withLock { value } }
    }

    struct Rig {
        let temp: TempDir
        let paths: PercolatorPaths
        let clock = Clock()
        let store: AttachmentStore

        /// `agents`: the local ids each project's agents have (a project without an entry: unknown).
        init(agents: [ProjectID: Set<String>] = [:]) throws {
            temp = try TempDir()
            paths = PercolatorPaths(root: temp.url)
            let clock = self.clock
            store = AttachmentStore(paths: paths, host: PendingAttachmentStoreTests.host, now: { clock.now }, agentIDs: { agents[$0] })
            for project in [PendingAttachmentStoreTests.project, PendingAttachmentStoreTests.other] {
                try FileManager.default.createDirectory(at: paths.projectDirectory(project), withIntermediateDirectories: true)
            }
        }

        func location(_ project: ProjectID = PendingAttachmentStoreTests.project, _ agent: AgentID = PendingAttachmentStoreTests.pendingID) throws -> AttachmentLocation {
            try store.location(project: project, agent: agent)
        }

        @discardableResult
        func put(_ text: String, in location: AttachmentLocation) async throws -> AttachmentInfo {
            let data = Data(text.utf8)
            let upload = try store.makeUploadFile(in: location)
            try data.write(to: upload)
            return try await store.commit(upload: upload, in: location, id: AttachmentID(hashing: data), name: "\(text).txt",
                                          mimeType: "text/plain", kind: .file, size: Int64(data.count))
        }

        func exists(_ location: AttachmentLocation) -> Bool { FileManager.default.fileExists(atPath: location.directory.path) }

        /// The directory and everything directly in it, as if last touched `seconds` before the store's clock.
        func backdate(_ location: AttachmentLocation, by seconds: TimeInterval) throws {
            let manager = FileManager.default
            let date = clock.now.addingTimeInterval(-seconds)
            for name in try manager.contentsOfDirectory(atPath: location.directory.path) {
                try manager.setAttributes([.modificationDate: date], ofItemAtPath: location.directory.appending(path: name).path)
            }
            try manager.setAttributes([.modificationDate: date], ofItemAtPath: location.directory.path)
        }
    }

    @Test func movePendingRenamesTheDirectoryWithItsFiles() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let from = try rig.location()
        let to = try rig.location(Self.other)
        let info = try await rig.put("a", in: from)
        try await rig.store.movePending(from: from, to: to)
        #expect(!rig.exists(from))
        #expect(await rig.store.info(info.id, in: to) == info)
        #expect(await rig.store.fileURL(info.id, in: to) != nil)
        #expect(try AttachmentStoreTests.mode(to.directory) == 0o700)
    }

    @Test func movePendingIsRefusedWhileAnUploadIsOpenAndWorksAfter() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let from = try rig.location()
        let to = try rig.location(Self.other)
        try await rig.put("a", in: from)
        rig.store.holds.hold(from.directory)
        let error = await #expect(throws: ProtocolError.self) { try await rig.store.movePending(from: from, to: to) }
        #expect(error?.code == .invalidRequest)
        #expect(rig.exists(from) && !rig.exists(to))
        rig.store.holds.release(from.directory)
        try await rig.store.movePending(from: from, to: to)
        #expect(!rig.exists(from) && rig.exists(to))
    }

    @Test func movePendingIsRefusedWhenTheTargetExists() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let from = try rig.location()
        let to = try rig.location(Self.other)
        try await rig.put("a", in: from)
        try await rig.put("b", in: to)
        let error = await #expect(throws: ProtocolError.self) { try await rig.store.movePending(from: from, to: to) }
        #expect(error?.code == .invalidRequest)
        #expect(rig.exists(from), "the source is untouched")
        #expect(await rig.store.index(in: to).count == 1, "the target is untouched")
    }

    /// A cancelled begin leaves `attachments/<agent>/.uploads` behind: that empty shell never blocks a move.
    @Test func movePendingReplacesAnEmptyShellAtTheTarget() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let from = try rig.location()
        let to = try rig.location(Self.other)
        let info = try await rig.put("a", in: from)
        _ = try rig.store.makeUploadFile(in: to)
        try await rig.store.movePending(from: from, to: to)
        #expect(!rig.exists(from))
        #expect(await rig.store.info(info.id, in: to) == info)
    }

    @Test func discardPendingReportsAFailedRemoval() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let location = try rig.location()
        try await rig.put("a", in: location)
        let attachments = location.directory.deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: attachments.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: attachments.path) }
        await #expect(throws: (any Error).self) { try await rig.store.discardPending(location) }
        #expect(rig.exists(location))
    }

    @Test func movePendingWithNothingStagedDoesNothing() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let to = try rig.location(Self.other)
        try await rig.store.movePending(from: try rig.location(), to: to)
        #expect(!rig.exists(to), "no empty directory is made")
    }

    @Test func movePendingIntoAGoneProjectIsNotFoundAndKeepsTheSource() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let from = try rig.location()
        try await rig.put("a", in: from)
        let gone = try rig.location(ProjectID(host: Self.host, local: "gone"))
        let error = await #expect(throws: ProtocolError.self) { try await rig.store.movePending(from: from, to: gone) }
        #expect(error?.code == .notFound)
        #expect(rig.exists(from))
    }

    @Test func discardPendingRemovesTheDirectoryAndUnknownIsFine() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let location = try rig.location()
        try await rig.put("a", in: location)
        try await rig.store.discardPending(location)
        #expect(!rig.exists(location))
        try await rig.store.discardPending(location)
    }

    @Test func discardPendingIsRefusedWhileAnUploadIsOpen() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let location = try rig.location()
        try await rig.put("a", in: location)
        rig.store.holds.hold(location.directory)
        let error = await #expect(throws: ProtocolError.self) { try await rig.store.discardPending(location) }
        #expect(error?.code == .invalidRequest)
        #expect(rig.exists(location))
    }

    @Test func theSweepRemovesOnlyOrphanDirectoriesWithNoSentEntryPastADay() async throws {
        let rig = try Rig(agents: [Self.project: [Self.ownedID.local]])
        defer { rig.temp.remove() }
        let day: TimeInterval = 24 * 3600
        let old = try rig.location(Self.project, Self.pendingID)
        let young = try rig.location(Self.project, AgentID(host: Self.host, local: "11111111-1111-4111-8111-111111111111"))
        let sent = try rig.location(Self.project, AgentID(host: Self.host, local: "22222222-2222-4222-8222-222222222222"))
        let held = try rig.location(Self.project, AgentID(host: Self.host, local: "33333333-3333-4333-8333-333333333333"))
        let owned = try rig.location(Self.project, Self.ownedID)
        for location in [old, young, held, owned] { try await rig.put("x", in: location) }
        let sentInfo = try await rig.put("x", in: sent)
        try await rig.store.markSent([sentInfo.id], in: sent)
        rig.store.holds.hold(held.directory)
        try rig.backdate(young, by: day - 60)
        for location in [old, sent, held, owned] { try rig.backdate(location, by: day + 60) }
        await rig.store.sweep()
        #expect(!rig.exists(old), "no agent, nothing sent, past 24 h")
        #expect(rig.exists(young), "younger than 24 h")
        #expect(rig.exists(sent), "a sent entry is never swept")
        #expect(rig.exists(held), "an open upload holds it")
        #expect(rig.exists(owned), "an agent of the project has the id")
    }

    /// The startup `clearUploads` removes `.uploads/`, which bumps the directory's own time: that must not keep it alive.
    @Test func removingTheUploadsFolderDoesNotRefreshAPendingDirectory() async throws {
        let rig = try Rig(agents: [Self.project: []])
        defer { rig.temp.remove() }
        let location = try rig.location()
        try await rig.put("x", in: location)
        try rig.backdate(location, by: 3 * 24 * 3600)
        await rig.store.clearUploads()
        let bumped = try #require(try FileManager.default.attributesOfItem(atPath: location.directory.path)[.modificationDate] as? Date)
        #expect(bumped > rig.clock.now, "the folder removal did touch the directory")
        await rig.store.sweep()
        #expect(!rig.exists(location))
    }

    @Test func theSweepLeavesDirectoriesThatAreNotPendingIDs() async throws {
        let rig = try Rig(agents: [Self.project: []])
        defer { rig.temp.remove() }
        let location = try rig.location(Self.project, AgentID(host: Self.host, local: "legacy-agent"))
        try await rig.put("x", in: location)
        try rig.backdate(location, by: 3 * 24 * 3600)
        await rig.store.sweep()
        #expect(rig.exists(location), "only a UUID-named directory is a pending one")
    }

    @Test func theSweepLeavesAProjectWhoseAgentsAreUnknown() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let location = try rig.location()
        try await rig.put("x", in: location)
        try rig.backdate(location, by: 3 * 24 * 3600)
        await rig.store.sweep()
        #expect(rig.exists(location))
    }

    @Test func theSweepMatchesAnAgentIDOnlyInItsOwnProject() async throws {
        let rig = try Rig(agents: [Self.project: [], Self.other: [Self.pendingID.local]])
        defer { rig.temp.remove() }
        let mine = try rig.location(Self.project)
        let theirs = try rig.location(Self.other)
        for location in [mine, theirs] {
            try await rig.put("x", in: location)
            try rig.backdate(location, by: 2 * 24 * 3600)
        }
        await rig.store.sweep()
        #expect(!rig.exists(mine))
        #expect(rig.exists(theirs))
    }
}
