import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// ADR 0004 (#474): `files.read`/`readRange`/`watch` read the workspace plus the absolute paths the session's agents
/// touched, from their conversations as the hub holds them.
@Suite(.timeLimit(.minutes(1))) struct FileServicePreviewTests {
    struct Rig {
        let f: ManagerFixture
        let service: FileService
        let watching = FakeWatching()
        /// Outside every workspace: only touched paths in it are readable.
        let outside: TempDir
        let session: Session
        let agent: AgentID

        static func make(reader: (@Sendable (URL, String) throws -> FileContent)? = nil, home: String? = nil) async throws -> Rig {
            let f = try await ManagerFixture.make()
            let outside = try TempDir()
            let project = try await f.manager.addProject(path: f.repo.path)
            let session = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "s", workspace: .root)).session
            let agent = try #require(session.agents.first?.id)
            let watching = FakeWatching()
            let agents = f.agents
            let service = FileService(
                store: f.store, clock: ManualClock(), hub: f.hub,
                reader: reader ?? { try FileReader.content(at: $0, path: $1) },
                touched: { await agents.touchedPaths(in: $0) }, home: home ?? outside.url.path,
                followers: FileFollowers(watching: watching, clock: ManualClock())
            )
            return Rig(f: f, service: service, outside: outside, session: session, agent: agent)
        }

        func say(_ text: String, thinking: Bool = false) {
            f.agents.hub.publish(
                .assistantBlocks(AssistantBlocks(messageID: UUID().uuidString, parentToolUseID: nil, startIndex: 0, blocks: [thinking ? .thinking(text) : .text(text)])),
                for: agent
            )
        }

        func write(_ name: String, _ text: String = "hi") throws -> URL {
            let url = outside.url.appending(path: name)
            try Data(text.utf8).write(to: url)
            return url
        }

        func remove() {
            outside.remove()
            f.temp.remove()
        }
    }

    private func refusal(_ body: () async throws -> some Any) async -> ProtocolError? {
        do {
            _ = try await body()
            return nil
        } catch {
            return error as? ProtocolError ?? ProtocolError(code: .internalError, message: "\(error)")
        }
    }

    @Test func anUntouchedPathOutsideIsRefusedWithoutNamingItAndATouchedOneReads() async throws {
        let rig = try await Rig.make()
        defer { rig.remove() }
        let file = try rig.write("cv.txt")
        let refused = await refusal { try await rig.service.read(rig.session.id, path: file.path) }
        #expect(refused?.code == .outsideWorkspace)
        #expect(refused?.message.contains("cv.txt") == false)

        rig.say("Saved it to `\(file.path)`.")
        #expect(try await rig.service.read(rig.session.id, path: file.path) == .text("hi", truncated: false, size: 2))
    }

    @Test func aPathOnlyInThinkingOrAnotherSessionsAgentIsRefused() async throws {
        let rig = try await Rig.make()
        defer { rig.remove() }
        let file = try rig.write("secret.txt")
        rig.say("maybe `\(file.path)`", thinking: true)
        #expect(await refusal { try await rig.service.read(rig.session.id, path: file.path) }?.code == .outsideWorkspace)

        let project = try #require(await rig.f.store.project(rig.session.projectID))
        let other = try await rig.f.manager.createSession(SessionCreateParams(projectID: project.id, name: "o", workspace: .root)).session
        rig.f.agents.hub.publish(
            .assistantBlocks(AssistantBlocks(messageID: "m", parentToolUseID: nil, startIndex: 0, blocks: [.text("`\(file.path)`")])),
            for: try #require(other.agents.first?.id)
        )
        #expect(await refusal { try await rig.service.read(rig.session.id, path: file.path) }?.code == .outsideWorkspace)
    }

    @Test func tmpAndPrivateTmpAreTheSameFileEitherWayRound() async throws {
        let rig = try await Rig.make()
        defer { rig.remove() }
        let file = try rig.write("a.txt")
        // TempDir is canonical (`/private/tmp/…`): mention it as `/tmp/…`, read it as written by the agent and canonically.
        let short = file.path.replacing("/private/tmp/", with: "/tmp/", maxReplacements: 1)
        rig.say("[a](\(short))")
        #expect(try await rig.service.read(rig.session.id, path: short) == .text("hi", truncated: false, size: 2))
        #expect(try await rig.service.read(rig.session.id, path: file.path) == .text("hi", truncated: false, size: 2))
    }

    /// A touched file later replaced by a symlink is never followed: the link's target was never touched.
    @Test func aTouchedPathSwappedForASymlinkIsNotFollowed() async throws {
        let rig = try await Rig.make()
        defer { rig.remove() }
        let file = try rig.write("out.txt")
        let secret = try rig.write("secret.txt", "key")
        rig.say("`\(file.path)`")
        _ = try await rig.service.read(rig.session.id, path: file.path)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: secret)
        #expect(await refusal { try await rig.service.read(rig.session.id, path: file.path) }?.code == .notFound)
        #expect(await refusal { try await rig.service.readRange(rig.session.id, path: file.path, offset: 0, length: 3) }?.code == .notFound)
    }

    @Test func aTouchedPathWithDotDotCountsAsNothing() async throws {
        let rig = try await Rig.make()
        defer { rig.remove() }
        let file = try rig.write("e.txt")
        rig.say("`\(rig.outside.url.path)/sub/../e.txt`")
        #expect(await refusal { try await rig.service.read(rig.session.id, path: file.path) }?.code == .outsideWorkspace)
    }

    @Test func absoluteWorkspacePathsReadAndDotDotIsRefused() async throws {
        let rig = try await Rig.make()
        defer { rig.remove() }
        let readme = rig.f.repo.appending(path: "README.md").path
        guard case .text = try await rig.service.read(rig.session.id, path: readme) else {
            Issue.record("expected text")
            return
        }
        #expect(await refusal { try await rig.service.read(rig.session.id, path: rig.f.repo.path + "/../x") }?.code == .outsideWorkspace)
        #expect(await refusal { try await rig.service.read(rig.session.id, path: "/tmp/a\u{0}b") }?.code == .invalidRequest)
    }

    @Test func homeRelativeRequestsExpandAgainstTheHome() async throws {
        let rig = try await Rig.make()
        defer { rig.remove() }
        // The agent's `~/` expands against the daemon user's home (`TouchedPathsTests`); a request's against the service's.
        let file = try rig.write("b.txt")
        rig.say("`\(file.path)`")
        #expect(try await rig.service.read(rig.session.id, path: "~/b.txt") == .text("hi", truncated: false, size: 2))
    }

    @Test func aDiscardedConversationForgetsItsPaths() async throws {
        let rig = try await Rig.make()
        defer { rig.remove() }
        let file = try rig.write("c.txt")
        rig.say("`\(file.path)`")
        _ = try await rig.service.read(rig.session.id, path: file.path)
        // Cleared or evicted, then rebuilt from a transcript that never named it (this agent has none).
        await rig.f.agents.discardConversation(rig.agent)
        #expect(await refusal { try await rig.service.read(rig.session.id, path: file.path) }?.code == .outsideWorkspace)
    }

    @Test func anArchivedSessionReadsNothing() async throws {
        let rig = try await Rig.make()
        defer { rig.remove() }
        let file = try rig.write("d.txt")
        rig.say("`\(file.path)`")
        _ = try await rig.f.manager.archiveSession(SessionArchiveParams(sessionID: rig.session.id, removeWorktree: false, force: true))
        #expect(await refusal { try await rig.service.read(rig.session.id, path: file.path) }?.code == .invalidRequest)
        #expect(await rig.f.agents.touchedPaths(in: rig.session.id).isEmpty)
    }

    @Test func rangesFollowTheSameScope() async throws {
        let rig = try await Rig.make()
        defer { rig.remove() }
        let file = try rig.write("e.bin", "abcdef")
        #expect(await refusal { try await rig.service.readRange(rig.session.id, path: file.path, offset: 0, length: 4) }?.code == .outsideWorkspace)
        rig.say("![e](\(file.path))")
        let chunk = try await rig.service.readRange(rig.session.id, path: file.path, offset: 2, length: 2)
        #expect(chunk.data == Data("cd".utf8))
        #expect(chunk.total == 6)
        let relative = try await rig.service.readRange(rig.session.id, path: "README.md", offset: 0, length: 1)
        #expect(relative.data.count == 1)
    }

    @Test func aWatchFollowsTheScopeAndEndsWhenTheSessionIsArchived() async throws {
        let rig = try await Rig.make()
        defer { rig.remove() }
        let file = try rig.write("f.md")
        #expect(await refusal { try await rig.service.watch(rig.session.id, path: file.path) }?.code == .outsideWorkspace)
        rig.say("`\(file.path)`")
        var events = try await rig.service.watch(rig.session.id, path: file.path).makeAsyncIterator()
        _ = try await rig.f.manager.archiveSession(SessionArchiveParams(sessionID: rig.session.id, removeWorktree: false, force: true))
        #expect(await events.next() == nil)
    }

    @Test func aPrivacyDenialUnderTheHomesDownloadsSaysMacOSNeedsPermission() async throws {
        let rig = try await Rig.make(reader: { _, _ in throw ProtocolError(code: .permissionDenied, message: "no") }, home: "/Users/someone")
        defer { rig.remove() }
        let guarded = "/Users/someone/Downloads/cv.pdf"
        rig.say("`\(guarded)`")
        let refused = await refusal { try await rig.service.read(rig.session.id, path: guarded) }
        #expect(refused == ProtocolError(code: .permissionDenied, message: FileService.privacyMessage))
    }
}
