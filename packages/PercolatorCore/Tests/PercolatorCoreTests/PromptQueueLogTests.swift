import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// The persisted prompt queue (#148).
@Suite struct PromptQueueLogTests {
    private static let agent = AgentID(host: HostID(rawValue: "t"), local: "a1")
    private static let t0 = Date(timeIntervalSince1970: 1_792_000_000)

    private static func queue(paused: Bool = false) -> PromptQueue {
        PromptQueue(items: [QueuedPrompt(id: "q1", text: "one", queuedAt: t0), QueuedPrompt(id: "q2", text: "two", queuedAt: t0)], paused: paused)
    }

    private func make() throws -> (TempDir, PromptQueueLog) {
        let temp = try TempDir()
        return (temp, PromptQueueLog(directory: temp.url.appending(path: "queue", directoryHint: .isDirectory)))
    }

    @Test func aWrittenQueueReadsBackPausedBecauseItsDaemonIsGone() throws {
        let (temp, log) = try make()
        defer { temp.remove() }
        try log.write(Self.queue(), for: Self.agent)
        let read = log.read(Self.agent)
        #expect(read.items == Self.queue().items)
        #expect(read.paused)
    }

    @Test func aMissingFileIsAnEmptyQueue() throws {
        let (temp, log) = try make()
        defer { temp.remove() }
        #expect(log.read(Self.agent) == PromptQueue())
    }

    @Test func garbageIsAnEmptyQueue() throws {
        let (temp, log) = try make()
        defer { temp.remove() }
        try log.write(Self.queue(), for: Self.agent)
        try Data("not json {".utf8).write(to: try #require(log.url(for: Self.agent)))
        #expect(log.read(Self.agent) == PromptQueue())
    }

    @Test func aValidVersionWithAMalformedQueueIsAnEmptyQueue() throws {
        let (temp, log) = try make()
        defer { temp.remove() }
        try log.write(Self.queue(), for: Self.agent)
        try Data(#"{"version":1,"queue":{"items":"nope"}}"#.utf8).write(to: try #require(log.url(for: Self.agent)))
        #expect(log.read(Self.agent) == PromptQueue())
    }

    @Test func aNewerVersionIsAnEmptyQueue() throws {
        let (temp, log) = try make()
        defer { temp.remove() }
        try log.write(Self.queue(), for: Self.agent)
        let url = try #require(log.url(for: Self.agent))
        let text = try String(contentsOf: url, encoding: .utf8).replacingOccurrences(of: "\"version\":1", with: "\"version\":2")
        #expect(text.contains("\"version\":2"))
        try Data(text.utf8).write(to: url)
        #expect(log.read(Self.agent) == PromptQueue())
    }

    @Test func aFileWithoutAVersionIsAnEmptyQueue() throws {
        let (temp, log) = try make()
        defer { temp.remove() }
        try log.write(Self.queue(), for: Self.agent)
        try Data(#"{"queue":{"items":[{"id":"q","text":"x","queuedAt":0}]}}"#.utf8).write(to: try #require(log.url(for: Self.agent)))
        #expect(log.read(Self.agent) == PromptQueue())
    }

    @Test func anOversizedFileIsAnEmptyQueue() throws {
        let (temp, log) = try make()
        defer { temp.remove() }
        try log.write(Self.queue(), for: Self.agent)
        try Data(repeating: 0x20, count: PromptQueueLog.maxReadBytes + 1).write(to: try #require(log.url(for: Self.agent)))
        #expect(log.read(Self.agent) == PromptQueue())
    }

    /// The fullest queue the daemon accepts (the item count, the text budget, every byte escaped in the file) loads whole.
    @Test func aFullQueueOfMaxSizeItemsLoadsWhole() throws {
        let (temp, log) = try make()
        defer { temp.remove() }
        let perItem = PromptQueue.maxTotalTextBytes / PromptQueue.maxItems
        let items = (0..<PromptQueue.maxItems).map { index in
            QueuedPrompt(id: UUID().uuidString.lowercased(), text: String(repeating: "\u{01}", count: perItem - 1) + "\(index % 10)", queuedAt: Self.t0)
        }
        let full = PromptQueue(items: items)
        #expect(full.textBytes <= PromptQueue.maxTotalTextBytes)
        try log.write(full, for: Self.agent)
        let url = try #require(log.url(for: Self.agent))
        let size = try #require(try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int)
        // Escaped, it is bigger than the old 2 MiB limit, which would have read it as an empty queue.
        #expect(size > 2 * 1024 * 1024)
        #expect(size <= PromptQueueLog.maxReadBytes)
        let read = log.read(Self.agent)
        #expect(read.items == items)
        #expect(read.paused)
    }

    /// A hand-edited file with one item past the text budget loses that item only.
    @Test func anOverCapItemInAHandEditedFileIsDroppedAndTheOthersLoad() throws {
        let (temp, log) = try make()
        defer { temp.remove() }
        let url = try #require(log.url(for: Self.agent))
        try log.write(Self.queue(), for: Self.agent)
        let huge = String(repeating: "z", count: PromptQueue.maxTotalTextBytes + 1)
        let json = #"{"version":1,"queue":{"items":["# + #"{"id":"q1","text":"one","queuedAt":"2026-10-30T10:00:00Z"},"#
            + #"{"id":"big","text":""# + huge + #"","queuedAt":"2026-10-30T10:00:00Z"},"#
            + #"{"id":"q2","text":"two","queuedAt":"2026-10-30T10:00:00Z"}],"paused":false}}"#
        try Data(json.utf8).write(to: url)
        let read = log.read(Self.agent)
        #expect(read.items.map(\.id) == ["q1", "q2"])
        #expect(read.items.map(\.text) == ["one", "two"])
        #expect(read.paused)
    }

    @Test func writingAnEmptyQueueRemovesTheFile() throws {
        let (temp, log) = try make()
        defer { temp.remove() }
        try log.write(Self.queue(), for: Self.agent)
        let url = try #require(log.url(for: Self.agent))
        #expect(FileManager.default.fileExists(atPath: url.path))
        try log.write(PromptQueue(paused: true), for: Self.agent)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func anUnsafeAgentIDWritesNothing() throws {
        let (temp, log) = try make()
        defer { temp.remove() }
        let unsafe = AgentID(host: HostID(rawValue: "t"), local: "../escape")
        #expect(log.url(for: unsafe) == nil)
        try log.write(Self.queue(), for: unsafe)
        #expect(log.read(unsafe) == PromptQueue())
        #expect(!FileManager.default.fileExists(atPath: temp.url.appending(path: "escape.json").path))
        #expect(!FileManager.default.fileExists(atPath: log.directory.path))
    }

    @Test func theFileIsPrivate() throws {
        let (temp, log) = try make()
        defer { temp.remove() }
        try log.write(Self.queue(), for: Self.agent)
        let file = try FileManager.default.attributesOfItem(atPath: try #require(log.url(for: Self.agent)).path)
        let directory = try FileManager.default.attributesOfItem(atPath: log.directory.path)
        #expect((file[.posixPermissions] as? Int) == 0o600)
        #expect((directory[.posixPermissions] as? Int) == 0o700)
    }

    @Test func aWriteWhereTheDirectoryCannotBeMadeThrows() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let blocker = temp.url.appending(path: "queue")
        try Data().write(to: blocker)
        let log = PromptQueueLog(directory: blocker)
        #expect(throws: (any Error).self) { try log.write(Self.queue(), for: Self.agent) }
    }
}
