import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct TranscriptTailTests {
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
        while collected.json.count < count { do { try await Task.sleep(for: .milliseconds(10)) } catch { return } }
    }

    @Test(.timeLimit(.minutes(1)))
    func publishesAppendedLinesInOrderEvenWhenAWriteSplitsALine() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "t.jsonl")
        try Data().write(to: url)
        let collected = Collected()
        let tail = TranscriptTail(locate: { url }, makeDecoder: { ClaudeTranscriptDecoder() }, interval: .milliseconds(10), publish: { collected.add($0) })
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
        let tail = TranscriptTail(locate: { url }, makeDecoder: { ClaudeTranscriptDecoder() }, interval: .milliseconds(10), publish: { collected.add($0) })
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
    func anAppendedUserLinePublishesItsTimestampAsSentAt() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "t.jsonl")
        try Data().write(to: url)
        let seen = Mutex<[AgentEvent]>([])
        let tail = TranscriptTail(locate: { url }, makeDecoder: { ClaudeTranscriptDecoder() }, interval: .milliseconds(10), publish: { event in seen.withLock { $0.append(event) } })
        await tail.start()
        try append(#"{"type":"user","uuid":"u1","timestamp":"2026-10-19T13:38:02.226Z","message":{"role":"user","content":"hi"}}"# + "\n", to: url)
        while seen.withLock({ $0.isEmpty }) { do { try await Task.sleep(for: .milliseconds(10)) } catch { break } }
        await tail.stop()
        let expected = try #require(ClaudeAdapter.timestamp("2026-10-19T13:38:02.226Z"))
        #expect(seen.withLock { $0 } == [.userMessage(UserMessage(id: "u1", text: "hi", parentToolUseID: nil, sentAt: expected))])
    }

    @Test(.timeLimit(.minutes(1)))
    func stopReadsOnceMoreSoNothingWrittenJustBeforeIsLost() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "t.jsonl")
        try Data().write(to: url)
        let collected = Collected()
        let tail = TranscriptTail(locate: { url }, makeDecoder: { ClaudeTranscriptDecoder() }, interval: .seconds(3600), publish: { collected.add($0) })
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
            locate: { FileManager.default.fileExists(atPath: url.path) ? url : nil }, makeDecoder: { ClaudeTranscriptDecoder() }, interval: .milliseconds(10),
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

    @Test(.timeLimit(.minutes(1)))
    func aTailStoppedBeforeItStartsPublishesNothing() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "t.jsonl")
        try append(try String(contentsOf: ClaudeFixtures.url(Self.fixture), encoding: .utf8), to: url)
        let collected = Collected()
        let tail = TranscriptTail(locate: { url }, makeDecoder: { ClaudeTranscriptDecoder() }, interval: .milliseconds(10), publish: { collected.add($0) })
        await tail.stop()
        await tail.start()
        try await Task.sleep(for: .milliseconds(100))
        await tail.stop()
        #expect(collected.json.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func nothingIsPublishedAfterStopAndAStoppedTailNeverStartsAgain() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "t.jsonl")
        try Data().write(to: url)
        let collected = Collected()
        let tail = TranscriptTail(locate: { url }, makeDecoder: { ClaudeTranscriptDecoder() }, interval: .milliseconds(10), publish: { collected.add($0) })
        await tail.start()
        await tail.stop()
        await tail.start()
        try append(try String(contentsOf: ClaudeFixtures.url(Self.fixture), encoding: .utf8), to: url)
        try await Task.sleep(for: .milliseconds(100)) // ten poll intervals
        await tail.stop()
        #expect(collected.json.isEmpty)
    }

    @Test func onlyUnknownTranscriptsCreatedSinceADateAreCandidates() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let workspace = temp.url.appending(path: "ws", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let environment = ["CLAUDE_CONFIG_DIR": temp.url.appending(path: "claude").path]
        let folder = temp.url.appending(path: "claude/projects/\(ClaudeTranscripts.folderName(forWorkspace: workspace))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let old = UUID().uuidString.lowercased(), known = UUID().uuidString.lowercased(), fresh = UUID().uuidString.lowercased()
        for id in [old, known, fresh] { try "{}\n".write(to: folder.appending(path: "\(id).jsonl"), atomically: true, encoding: .utf8) }
        // Created long ago but written just now (another agent's conversation, or a hand-run `claude`, resumed): not one.
        try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: folder.appending(path: "\(old).jsonl").path)

        let since = Date(timeIntervalSinceNow: -60)
        #expect(ClaudeTranscripts.created(in: workspace, environment: environment, since: since, excluding: [known]) == [fresh])
        #expect(ClaudeTranscripts.created(in: workspace, environment: environment, since: since, excluding: [known, fresh]).isEmpty)
        #expect(ClaudeTranscripts.created(in: workspace, environment: environment, since: Date(timeIntervalSinceNow: 60), excluding: []).isEmpty)
        #expect(Set(ClaudeTranscripts.created(in: workspace, environment: environment, since: since, excluding: [])) == [known, fresh])
    }

    private func longWorkspace(in temp: TempDir) throws -> URL {
        var url = temp.url.appending(path: "ws", directoryHint: .isDirectory)
        for letter in ["a", "b", "c"] { url = url.appending(path: String(repeating: letter, count: 60), directoryHint: .isDirectory) }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func aLongWorkspaceAdoptsFromClaudesTruncatedFolder() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let workspace = try longWorkspace(in: temp)
        let name = ClaudeTranscripts.folderName(forWorkspace: workspace)
        #expect(name.count > 200)
        let environment = ["CLAUDE_CONFIG_DIR": temp.url.appending(path: "claude").path]
        let projects = temp.url.appending(path: "claude/projects", directoryHint: .isDirectory)
        let truncated = projects.appending(path: "\(name.prefix(200))-x9f3k2", directoryHint: .isDirectory)
        let unrelated = projects.appending(path: "\(String(name.prefix(199)))Z-x9f3k2", directoryHint: .isDirectory)
        let noDash = projects.appending(path: "\(name.prefix(200))x9f3k2", directoryHint: .isDirectory) // same 200 characters, no "-" continuation
        let fresh = UUID().uuidString.lowercased(), other = UUID().uuidString.lowercased(), third = UUID().uuidString.lowercased()
        for (folder, id) in [(truncated, fresh), (unrelated, other), (noDash, third)] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try "{}\n".write(to: folder.appending(path: "\(id).jsonl"), atomically: true, encoding: .utf8)
        }
        let since = Date(timeIntervalSinceNow: -60)
        #expect(ClaudeTranscripts.created(in: workspace, environment: environment, since: since, excluding: []) == [fresh])
    }

    @Test func aLongWorkspaceWithItsExactFolderDoesNotScanTheOthers() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let workspace = try longWorkspace(in: temp)
        let name = ClaudeTranscripts.folderName(forWorkspace: workspace)
        let environment = ["CLAUDE_CONFIG_DIR": temp.url.appending(path: "claude").path]
        let projects = temp.url.appending(path: "claude/projects", directoryHint: .isDirectory)
        let exact = UUID().uuidString.lowercased(), sibling = UUID().uuidString.lowercased()
        for (folder, id) in [(name, exact), ("\(name.prefix(200))-x9f3k2", sibling)] {
            let url = projects.appending(path: folder, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try "{}\n".write(to: url.appending(path: "\(id).jsonl"), atomically: true, encoding: .utf8)
        }
        let since = Date(timeIntervalSinceNow: -60)
        #expect(ClaudeTranscripts.created(in: workspace, environment: environment, since: since, excluding: []) == [exact])
    }

    @Test func aShortWorkspaceNeverScansPrefixSiblings() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let workspace = temp.url.appending(path: "ws", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let name = ClaudeTranscripts.folderName(forWorkspace: workspace)
        let environment = ["CLAUDE_CONFIG_DIR": temp.url.appending(path: "claude").path]
        let sibling = temp.url.appending(path: "claude/projects/\(name)-more", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
        try "{}\n".write(to: sibling.appending(path: "\(UUID().uuidString.lowercased()).jsonl"), atomically: true, encoding: .utf8)
        #expect(ClaudeTranscripts.created(in: workspace, environment: environment, since: Date(timeIntervalSinceNow: -60), excluding: []).isEmpty)
    }

    // MARK: Chunked reads

    private static let chunk = 1024 * 1024

    /// Transcript lines for `turns` exchanges whose answers are `character` repeated; `pad` lengthens the first prompt.
    private func transcriptData(turns: Int, answer: String, pad: Int = 0, tag: String = "t") -> Data {
        var text = ""
        for turn in 0 ..< turns {
            let prompt = "prompt \(turn)" + (turn == 0 ? String(repeating: "p", count: pad) : "")
            text += #"{"type":"user","uuid":"\#(tag)-u-\#(turn)","message":{"role":"user","content":"\#(prompt)"}}"# + "\n"
            text += #"{"type":"assistant","message":{"id":"\#(tag)_msg_\#(turn)","role":"assistant","content":[{"type":"text","text":"\#(answer)-\#(turn)"}]}}"# + "\n"
        }
        return Data(text.utf8)
    }

    private func expectedJSON(of data: Data) -> [String] {
        var adapter = ClaudeAdapter(mode: .transcript)
        var result: [String] = []
        for line in data.split(separator: 0x0A) {
            for case let .event(event) in adapter.decode(Data(line)) {
                result.append(String(decoding: (try? PercolatorJSON.encoder().encode(event)) ?? Data(), as: UTF8.self))
            }
        }
        return result
    }

    private func write(_ data: Data, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
    }

    @Test(.timeLimit(.minutes(1)))
    func aTranscriptBeyondOneChunkYieldsEveryLineOnceInOrder() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "t.jsonl")
        try Data().write(to: url)
        let data = transcriptData(turns: 4000, answer: String(repeating: "a", count: 300))
        #expect(data.count > 3 * Self.chunk / 2)
        #expect(data[Self.chunk - 1] != 0x0A) // the first chunk boundary falls mid-line
        let collected = Collected()
        let tail = TranscriptTail(locate: { url }, makeDecoder: { ClaudeTranscriptDecoder() }, interval: .seconds(3600), publish: { collected.add($0) })
        await tail.start()
        try write(data, to: url)
        await tail.stop()
        let expected = expectedJSON(of: data)
        #expect(expected.count == 8000)
        #expect(collected.json == expected)
    }

    @Test(.timeLimit(.minutes(1)))
    func aMultibyteCharacterSplitAcrossAChunkBoundaryStaysIntact() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "t.jsonl")
        try Data().write(to: url)
        // Shift the file until the boundary falls inside a three-byte character.
        var data = Data()
        for pad in 0 ..< 3 {
            data = transcriptData(turns: 1200, answer: String(repeating: "\u{20AC}", count: 300), pad: pad)
            if data[Self.chunk] & 0xC0 == 0x80 { break }
        }
        #expect(data[Self.chunk] & 0xC0 == 0x80)
        let collected = Collected()
        let tail = TranscriptTail(locate: { url }, makeDecoder: { ClaudeTranscriptDecoder() }, interval: .seconds(3600), publish: { collected.add($0) })
        await tail.start()
        try write(data, to: url)
        await tail.stop()
        let expected = expectedJSON(of: data)
        #expect(collected.json == expected)
        #expect(collected.json.joined().contains("\u{FFFD}") == false)
    }

    @Test(.timeLimit(.minutes(1)))
    func aRewriteSmallerThanTheOffsetIsReadAgainFromItsStart() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "t.jsonl")
        try Data().write(to: url)
        let big = transcriptData(turns: 600, answer: String(repeating: "a", count: 300), tag: "big")
        let small = transcriptData(turns: 3, answer: "short", tag: "small")
        let collected = Collected()
        let tail = TranscriptTail(locate: { url }, makeDecoder: { ClaudeTranscriptDecoder() }, interval: .milliseconds(10), publish: { collected.add($0) })
        await tail.start()
        try write(big, to: url)
        await waitFor(expectedJSON(of: big).count, in: collected)
        #expect(collected.json == expectedJSON(of: big))
        try small.write(to: url)
        await waitFor(expectedJSON(of: big).count + expectedJSON(of: small).count, in: collected)
        await tail.stop()
        #expect(collected.json == expectedJSON(of: big) + expectedJSON(of: small))
    }
}

@Suite(.timeLimit(.minutes(1))) struct TranscriptMirroringTests {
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
        let url = f.transcriptURL(for: ConversationBoundsTests.conversationID)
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
        try Self.append(Self.turn(1), to: f.transcriptURL(for: ConversationBoundsTests.conversationID))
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
        #expect(await f.agents.newerConversationID(for: agent, in: session, project: project, since: since) == nil)
        let cleared = UUID().uuidString.lowercased()
        try Self.turn(1).write(to: f.transcriptURL(for: cleared))
        #expect(await f.agents.newerConversationID(for: agent, in: session, project: project, since: since) == cleared)

        try await f.store.updateSession(session.id) { $0.agents[0].previousConversationIDs.append(cleared) }
        #expect(await f.agents.newerConversationID(for: agent, in: session, project: project, since: since) == nil)
    }
}

/// Holds the agents' environment provider once armed, so a test can act while `startMirroring` is suspended in it.
private actor EnvironmentGate {
    private var armed = false
    private var held: CheckedContinuation<Void, Never>?
    private var onEnter: CheckedContinuation<Void, Never>?

    func arm() { armed = true }

    func pass() async {
        guard armed else { return }
        armed = false
        onEnter?.resume()
        onEnter = nil
        await withCheckedContinuation { held = $0 }
    }

    func entered() async {
        guard held == nil else { return }
        await withCheckedContinuation { onEnter = $0 }
    }

    func release() {
        held?.resume()
        held = nil
    }
}

@Suite(.timeLimit(.minutes(1))) struct MirroringReentrancyTests {
    private static func turn(_ index: Int) -> Data {
        let lines = ConversationBoundsTests.transcript(turns: index + 1, answerLength: 5).split(separator: 0x0A)
        return Data(lines[(index * 2)...].joined(separator: [0x0A])) + Data([0x0A])
    }

    private static func append(_ data: Data, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
    }

    private static func prepare(_ f: ManagerFixture) async throws -> (AgentID, Session, Project, URL) {
        let created = try await f.rootSession()
        try await ConversationBoundsTests.install(Self.turn(0), for: created, in: f)
        let session = try #require(await f.store.session(created.id))
        let project = try #require(await f.store.project(session.projectID))
        return (session.agents[0].id, session, project, f.transcriptURL(for: ConversationBoundsTests.conversationID))
    }

    @Test(.timeLimit(.minutes(1)))
    func concurrentStartsLeaveExactlyOneTail() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (agent, session, project, url) = try await Self.prepare(f)

        async let first: Void = f.agents.startMirroring(agent, in: session, project: project)
        async let second: Void = f.agents.startMirroring(agent, in: session, project: project)
        _ = await (first, second)
        try Self.append(Self.turn(1), to: url)
        for _ in 0 ..< 500 where await f.agents.conversation(of: agent).items.count < 4 { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(100)) // a second tail would publish the turn again within five intervals
        #expect(await f.agents.conversation(of: agent).items.count == 4)

        await f.agents.stopMirroring(agent)
        try Self.append(Self.turn(2), to: url)
        try await Task.sleep(for: .milliseconds(100))
        #expect(await f.agents.conversation(of: agent).items.count == 4)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func stoppingWhileAStartIsSuspendedInstallsNoTail(forget: Bool) async throws {
        let gate = EnvironmentGate()
        let f = try await ManagerFixture.make(environment: {
            await gate.pass()
            return ["PATH": "/usr/bin:/bin", "HOME": NSTemporaryDirectory()]
        })
        defer { f.temp.remove() }
        let (agent, session, project, url) = try await Self.prepare(f)

        await gate.arm()
        let start = Task { await f.agents.startMirroring(agent, in: session, project: project) }
        await gate.entered()
        if forget { await f.agents.forget([agent]) } else { await f.agents.stopMirroring(agent) }
        await gate.release()
        await start.value

        // The suspended call still loads the conversation (as a subscribe would), but follows nothing.
        #expect(await f.agents.conversation(of: agent).items.count == 2)
        try Self.append(Self.turn(1), to: url)
        try await Task.sleep(for: .milliseconds(100)) // five poll intervals of the fixture's tail
        #expect(await f.agents.conversation(of: agent).items.count == 2)
    }
}
