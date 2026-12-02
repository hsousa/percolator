import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// Runs git for real and keeps each command's arguments from `cat-file`/`rev-parse`/`merge-base` on.
private final class GitRecorder: CommandRunning {
    private let runner = ProcessRunner()
    private let recorded = Mutex<[[String]]>([])

    var commands: [[String]] { recorded.withLock { $0 } }
    func reset() { recorded.withLock { $0 = [] } }

    private func note(_ arguments: [String]) {
        guard let start = arguments.firstIndex(where: { ["cat-file", "rev-parse", "merge-base", "diff", "status"].contains($0) }) else { return }
        recorded.withLock { $0.append(Array(arguments[start...])) }
    }

    func run(
        _ executable: URL, arguments: [String], currentDirectory: URL?, environment: [String: String]?, timeout: Duration?
    ) async throws -> CommandResult {
        try await run(executable, arguments: arguments, currentDirectory: currentDirectory, environment: environment, timeout: timeout, input: nil)
    }

    func run(
        _ executable: URL, arguments: [String], currentDirectory: URL?, environment: [String: String]?, timeout: Duration?, input: Data?
    ) async throws -> CommandResult {
        note(arguments)
        return try await runner.run(
            executable, arguments: arguments, currentDirectory: currentDirectory, environment: environment, timeout: timeout, input: input
        )
    }

    func runData(
        _ executable: URL, arguments: [String], currentDirectory: URL?, environment: [String: String]?, timeout: Duration?,
        outputLimit: Int
    ) async throws -> DataCommandResult {
        note(arguments)
        return try await runner.runData(
            executable, arguments: arguments, currentDirectory: currentDirectory, environment: environment, timeout: timeout,
            outputLimit: outputLimit
        )
    }
}

/// `diff.blob` (#1153): either side of a changed file, its size, and its bytes up to the cap.
@Suite(.timeLimit(.minutes(1))) struct DiffBlobServiceTests {
    /// Bytes no UTF-8 decode survives: NUL, 0xFF, a lone continuation byte.
    static let before = Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0xFF, 0x80, 0x01])
    static let after = Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0xFE, 0x81, 0x02, 0x03])

    private struct Rig {
        let f: ManagerFixture
        let service: DiffService
        let session: Session

        let watching: FakeWatching
        let git: GitRecorder

        static func make(maxBlobBytes: Int64 = DiffBlob.maxBytes) async throws -> Rig {
            let f = try await ManagerFixture.make()
            let watching = FakeWatching()
            let git = GitRecorder()
            let service = DiffService(
                store: f.store, configs: ProjectConfigs(loader: ConfigLoader(paths: f.paths), worktrees: WorktreeService()),
                computer: DiffComputer(git: Git(runner: git)), watches: SessionWatches(watching: watching), debounce: .milliseconds(20),
                maxBlobBytes: maxBlobBytes
            )
            return Rig(f: f, service: service, session: try await f.rootSession(), watching: watching, git: git)
        }

        func write(_ data: Data, to name: String) throws {
            let url = f.repo.appending(path: name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }

        func blob(_ path: String, _ side: DiffBlobSide, sizeOnly: Bool = false) async throws -> DiffBlob {
            // Against HEAD, as these files are committed after the session started (#1154: its Session scope starts earlier).
            try await service.blob(session.id, path: path, side: side, sizeOnly: sizeOnly, target: .live(.uncommitted))
        }

        func expectRefused(_ path: String, _ side: DiffBlobSide, _ code: ProtocolError.Code) async {
            do {
                _ = try await blob(path, side)
                Issue.record("expected \(code) for \(side) of \(path)")
            } catch let error as ProtocolError {
                #expect(error.code == code, "\(side) of \(path)")
            } catch {
                Issue.record("unexpected \(error)")
            }
        }
    }

    @Test func aModifiedFileHasBothSidesByteForByte() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try rig.write(Self.before, to: "art/icon.png")
        try await GitFixture.commitAll("icon", in: rig.f.repo)
        try rig.write(Self.after, to: "art/icon.png")

        let base = try await rig.blob("art/icon.png", .base)
        #expect(base == DiffBlob(sessionID: rig.session.id, path: "art/icon.png", side: .base, size: 8, data: Self.before))
        let current = try await rig.blob("art/icon.png", .current)
        #expect(current == DiffBlob(sessionID: rig.session.id, path: "art/icon.png", side: .current, size: 9, data: Self.after))
    }

    @Test func aRenamedFileReadsItsBaseAtTheOldPath() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try rig.write(Self.before, to: "old.png")
        try await GitFixture.commitAll("icon", in: rig.f.repo)
        try await GitFixture.git(["mv", "old.png", "new.png"], in: rig.f.repo)

        #expect(try await rig.blob("new.png", .base).data == Self.before)
        #expect(try await rig.blob("new.png", .current).data == Self.before)
        await rig.expectRefused("old.png", .base, .notFound)
    }

    @Test func anAddedFileHasNoBaseAndADeletedFileNoCurrent() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try rig.write(Self.before, to: "gone.bin")
        try await GitFixture.commitAll("gone", in: rig.f.repo)
        try FileManager.default.removeItem(at: rig.f.repo.appending(path: "gone.bin"))
        try rig.write(Self.after, to: "new.bin")
        try rig.write(Self.after, to: "staged.bin")
        try await GitFixture.git(["add", "staged.bin"], in: rig.f.repo)

        #expect(try await rig.blob("gone.bin", .base).data == Self.before)
        await rig.expectRefused("gone.bin", .current, .notFound)
        #expect(try await rig.blob("new.bin", .current).data == Self.after)
        await rig.expectRefused("new.bin", .base, .notFound)
        #expect(try await rig.blob("staged.bin", .current).data == Self.after)
        await rig.expectRefused("staged.bin", .base, .notFound)
    }

    @Test func aSideOverTheCapOrAskedSizeOnlyComesWithoutBytes() async throws {
        let rig = try await Rig.make(maxBlobBytes: 8)
        defer { rig.f.temp.remove() }
        try rig.write(Self.after, to: "big.bin")
        try await GitFixture.commitAll("big", in: rig.f.repo)
        try rig.write(Self.before, to: "big.bin")

        let base = try await rig.blob("big.bin", .base)
        #expect(base.size == 9)
        #expect(base.data == nil)
        let current = try await rig.blob("big.bin", .current)
        #expect(current.size == 8)
        #expect(current.data == Self.before)

        for side in [DiffBlobSide.base, .current] {
            let sized = try await rig.blob("big.bin", side, sizeOnly: true)
            #expect(sized.data == nil)
            #expect(sized.size == (side == .base ? 9 : 8))
        }
    }

    /// Over the cap the size comes first and the blob is never streamed; within it, size then bytes.
    @Test func aBaseOverTheCapIsNeverStreamed() async throws {
        let rig = try await Rig.make(maxBlobBytes: 8)
        defer { rig.f.temp.remove() }
        try rig.write(Self.after, to: "big.bin")
        try rig.write(Self.before, to: "small.bin")
        try await GitFixture.commitAll("big", in: rig.f.repo)
        try rig.write(Self.before, to: "big.bin")
        try rig.write(Self.after, to: "small.bin")
        // A Diff tab is open: the watch holds the summary and its base.
        let (_, events) = try await rig.service.subscribe(rig.session.id, scope: .uncommitted)
        defer { withExtendedLifetime(events) {} }

        rig.git.reset()
        #expect(try await rig.blob("big.bin", .base).data == nil)
        #expect(rig.git.commands.map { Array($0.prefix(2)) } == [["cat-file", "-s"]])
        rig.git.reset()
        #expect(try await rig.blob("small.bin", .base).data == Self.before)
        #expect(rig.git.commands.map { Array($0.prefix(2)) } == [["cat-file", "-s"], ["cat-file", "blob"]])
    }

    /// With a Diff tab open, a blob is read at the base its summary was computed against (no `rev-parse`/`merge-base` per
    /// read); a base that moves under an untouched file changes that file's hash once the watch refreshes.
    @Test func aWatchedSessionReadsAtItsSummarysBase() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try rig.write(Self.before, to: "icon.png")
        try await GitFixture.commitAll("icon", in: rig.f.repo)
        try rig.write(Self.after, to: "icon.png")
        let (summary, events) = try await rig.service.subscribe(rig.session.id, scope: .uncommitted)
        let hash = try #require(summary.files.first { $0.path == "icon.png" }).hash

        // Amend HEAD's icon without touching the workspace file.
        let third = Data([0x89, 0x50, 0x4E, 0x47, 0x33])
        let object = rig.f.temp.url.appending(path: "third.bin")
        try third.write(to: object)
        let sha = try await GitFixture.git(["hash-object", "-w", object.path], in: rig.f.repo).trimmingCharacters(in: .whitespacesAndNewlines)
        try await GitFixture.git(["update-index", "--cacheinfo", "100644,\(sha),icon.png"], in: rig.f.repo)
        try await GitFixture.git(["commit", "--amend", "--no-edit", "-q"], in: rig.f.repo)

        rig.git.reset()
        #expect(try await rig.blob("icon.png", .base).data == Self.before)
        #expect(!rig.git.commands.contains { $0.first == "rev-parse" || $0.first == "merge-base" })

        rig.watching.fire()
        var iterator = events.makeAsyncIterator()
        let next = try #require(await iterator.next())
        #expect(try #require(next.files.first { $0.path == "icon.png" }).hash != hash)
        #expect(try await rig.blob("icon.png", .base).data == third)
    }

    @Test func anUnsafeOrUnchangedPathIsRefused() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        for bad in ["", "/etc/passwd", "../outside", "a/../../b"] {
            await rig.expectRefused(bad, .current, .invalidRequest)
        }
        await rig.expectRefused("README.md", .base, .notFound)
    }

    /// A tracked file turned into a symlink pointing outside the workspace: the current side never follows it.
    @Test func theCurrentSideNeverFollowsASymlink() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let outside = rig.f.temp.url.appending(path: "secret.bin")
        try Self.after.write(to: outside)
        try rig.write(Self.before, to: "link.bin")
        try await GitFixture.commitAll("link", in: rig.f.repo)
        try FileManager.default.removeItem(at: rig.f.repo.appending(path: "link.bin"))
        try FileManager.default.createSymbolicLink(at: rig.f.repo.appending(path: "link.bin"), withDestinationURL: outside)

        #expect(try await rig.blob("link.bin", .base).data == Self.before)
        await rig.expectRefused("link.bin", .current, .notFound)
    }

    @Test func rawGitOutputFailsLikeTextOutput() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        await #expect(throws: GitError.self) {
            _ = try await Git().data(["cat-file", "blob", "HEAD:missing.png"], in: rig.f.repo, limit: 8)
        }
        let readme = try await Git().data(["cat-file", "blob", "HEAD:README.md"], in: rig.f.repo, limit: 3)
        #expect(readme.data == Data("hel".utf8))
        #expect(readme.truncated)
    }

    @Test func anUnknownSessionIsNotFound() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        do {
            _ = try await rig.service.blob(
                SessionID(host: ManagerFixture.host, local: "nope"), path: "a", side: .base, sizeOnly: false, target: .live(.session)
            )
            Issue.record("expected notFound")
        } catch let error as ProtocolError {
            #expect(error.code == .notFound)
        }
    }
}
