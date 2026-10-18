import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite struct TranscriptTailTests {
    private final class Collected: Sendable {
        private let events = Mutex<[AgentEvent]>([])
        func add(_ event: AgentEvent) { events.withLock { $0.append(event) } }
        var json: [String] { events.withLock { $0.map { String(decoding: (try? PercolatorJSON.encoder().encode($0)) ?? Data(), as: UTF8.self) } } }
    }

    private static let fixture = "transcript-interrupt-then-deny"

    /// What the adapter makes of the fixture's lines: the reference the tail must reproduce.
    private func expectedJSON() throws -> [String] {
        try ClaudeFixtures.decode(Self.fixture, mode: .transcript).compactMap { output -> String? in
            guard case let .event(event) = output else { return nil }
            return String(decoding: try PercolatorJSON.encoder().encode(event), as: UTF8.self)
        }
    }

    private func append(_ text: String, to url: URL) throws {
        let data = Data(text.utf8)
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } else {
            try data.write(to: url)
        }
    }

    private func waitFor(_ count: Int, in collected: Collected) async {
        for _ in 0 ..< 500 where collected.json.count < count { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test(.timeLimit(.minutes(1)))
    func publishesAppendedLinesInOrderEvenWhenAWriteSplitsALine() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "t.jsonl")
        try Data().write(to: url)
        let collected = Collected()
        let tail = TranscriptTail(locate: { url }, interval: .milliseconds(10), publish: { collected.add($0) })
        await tail.start()

        let text = try String(contentsOf: ClaudeFixtures.url(Self.fixture), encoding: .utf8)
        let cut = text.index(text.startIndex, offsetBy: text.count / 2) // mid-line, almost surely
        try append(String(text[..<cut]), to: url)
        try await Task.sleep(for: .milliseconds(60))
        try append(String(text[cut...]), to: url)

        let expected = try expectedJSON()
        #expect(expected.count > 5)
        await waitFor(expected.count, in: collected)
        await tail.stop()
        #expect(collected.json == expected)
    }

    @Test(.timeLimit(.minutes(1)))
    func whatIsAlreadyInTheFileWhenItStartsIsNotPublishedAgain() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "t.jsonl")
        let text = try String(contentsOf: ClaudeFixtures.url(Self.fixture), encoding: .utf8)
        try text.write(to: url, atomically: true, encoding: .utf8)
        let collected = Collected()
        let tail = TranscriptTail(locate: { url }, interval: .milliseconds(10), publish: { collected.add($0) })
        await tail.start()
        try await Task.sleep(for: .milliseconds(100))
        #expect(collected.json.isEmpty)

        try append(text, to: url) // the same lines again, as new appends
        let expected = try expectedJSON()
        await waitFor(expected.count, in: collected)
        await tail.stop()
        #expect(collected.json == expected)
    }

    @Test(.timeLimit(.minutes(1)))
    func stopReadsOnceMoreSoNothingWrittenJustBeforeIsLost() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "t.jsonl")
        try Data().write(to: url)
        let collected = Collected()
        let tail = TranscriptTail(locate: { url }, interval: .seconds(3600), publish: { collected.add($0) })
        await tail.start()
        try append(try String(contentsOf: ClaudeFixtures.url(Self.fixture), encoding: .utf8), to: url)
        await tail.stop()
        #expect(collected.json == (try expectedJSON()))
    }

    @Test(.timeLimit(.minutes(1)))
    func aFileThatAppearsLaterIsReadFromItsStart() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "later.jsonl")
        let collected = Collected()
        let tail = TranscriptTail(
            locate: { FileManager.default.fileExists(atPath: url.path) ? url : nil }, interval: .milliseconds(10),
            publish: { collected.add($0) }
        )
        await tail.start()
        try await Task.sleep(for: .milliseconds(50))
        try append(try String(contentsOf: ClaudeFixtures.url(Self.fixture), encoding: .utf8), to: url)
        let expected = try expectedJSON()
        await waitFor(expected.count, in: collected)
        await tail.stop()
        #expect(collected.json == expected)
    }

    @Test func theNewestUnknownTranscriptSinceADateIsFound() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let workspace = temp.url.appending(path: "ws", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let environment = ["CLAUDE_CONFIG_DIR": temp.url.appending(path: "claude").path]
        let folder = temp.url.appending(path: "claude/projects/\(ClaudeTranscripts.folderName(forWorkspace: workspace))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let old = UUID().uuidString.lowercased(), known = UUID().uuidString.lowercased(), fresh = UUID().uuidString.lowercased()
        for id in [old, known, fresh] { try "{}\n".write(to: folder.appending(path: "\(id).jsonl"), atomically: true, encoding: .utf8) }
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: folder.appending(path: "\(old).jsonl").path)

        let since = Date(timeIntervalSinceNow: -60)
        #expect(ClaudeTranscripts.newest(in: workspace, environment: environment, since: since, excluding: [known]) == fresh)
        #expect(ClaudeTranscripts.newest(in: workspace, environment: environment, since: since, excluding: [known, fresh]) == nil)
        #expect(ClaudeTranscripts.newest(in: workspace, environment: environment, since: Date(timeIntervalSinceNow: 60), excluding: []) == nil)
    }
}

@Suite struct TranscriptMirroringTests {
    private static func turn(_ index: Int) -> Data {
        let all = ConversationBoundsTests.transcript(turns: index + 1, answerLength: 5)
        let lines = all.split(separator: 0x0A)
        return Data(lines[(index * 2)...].joined(separator: [0x0A])) + Data([0x0A])
    }

    private static func append(_ data: Data, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
    }

    private static func context(_ f: ManagerFixture, _ session: Session) async throws -> (Session, Project) {
        let stored = try #require(await f.store.session(session.id))
        let project = try #require(await f.store.project(stored.projectID))
        return (stored, project)
    }

    @Test(.timeLimit(.minutes(1)))
    func whatTheTUIAppendsReachesTheConversationAndStopsWithMirroring() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let created = try await f.rootSession()
        let agent = created.agents[0].id
        try await ConversationBoundsTests.install(Self.turn(0), for: created, in: f)
        let (session, project) = try await Self.context(f, created)

        await f.agents.startMirroring(agent, in: session, project: project)
        #expect(await f.agents.conversation(of: agent).items.count == 2)
        let url = f.transcriptURL(for: ConversationBoundsTests.claudeSessionID)
        try Self.append(Self.turn(1), to: url)
        for _ in 0 ..< 500 where await f.agents.conversation(of: agent).items.count < 4 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await f.agents.conversation(of: agent).items.count == 4)

        await f.agents.stopMirroring(agent)
        try Self.append(Self.turn(2), to: url)
        try await Task.sleep(for: .milliseconds(100)) // five poll intervals of the fixture's tail
        #expect(await f.agents.conversation(of: agent).items.count == 4)
    }

    @Test(.timeLimit(.minutes(1)))
    func aMirroredConversationIsNeverEvicted() async throws {
        let f = try await ManagerFixture.make(conversationIdleTimeout: .zero)
        defer { f.temp.remove() }
        let created = try await f.rootSession()
        let agent = created.agents[0].id
        try await ConversationBoundsTests.install(Self.turn(0), for: created, in: f)
        let (session, project) = try await Self.context(f, created)

        await f.agents.startMirroring(agent, in: session, project: project)
        #expect(await f.agents.evictIdleConversations().isEmpty)
        #expect(f.agents.hub.isLoaded(agent))
        await f.agents.stopMirroring(agent)
        #expect(await f.agents.evictIdleConversations() == [agent])
    }

    @Test(.timeLimit(.minutes(1)))
    func forgetStopsTheTail() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let created = try await f.rootSession()
        let agent = created.agents[0].id
        try await ConversationBoundsTests.install(Self.turn(0), for: created, in: f)
        let (session, project) = try await Self.context(f, created)

        await f.agents.startMirroring(agent, in: session, project: project)
        await f.agents.forget([agent])
        try Self.append(Self.turn(1), to: f.transcriptURL(for: ConversationBoundsTests.claudeSessionID))
        try await Task.sleep(for: .milliseconds(100)) // five poll intervals of the fixture's tail
        #expect(!f.agents.hub.isLoaded(agent))
    }

    @Test(.timeLimit(.minutes(1)))
    func aNewerTranscriptNoAgentKnowsIsFound() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let created = try await f.rootSession()
        try await ConversationBoundsTests.install(Self.turn(0), for: created, in: f)
        let (session, project) = try await Self.context(f, created)
        let agent = session.agents[0]
        let since = Date(timeIntervalSinceNow: -60)

        // Only the agent's own transcript is there: nothing newer.
        #expect(await f.agents.newerTranscriptID(for: agent, in: session, project: project, since: since) == nil)
        let cleared = UUID().uuidString.lowercased()
        try Self.turn(1).write(to: f.transcriptURL(for: cleared))
        #expect(await f.agents.newerTranscriptID(for: agent, in: session, project: project, since: since) == cleared)

        try await f.store.updateSession(session.id) { $0.agents[0].previousClaudeSessionIDs.append(cleared) }
        #expect(await f.agents.newerTranscriptID(for: agent, in: session, project: project, since: since) == nil)
    }
}
