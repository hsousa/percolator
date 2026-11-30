import Foundation
import Testing
import PercolatorProtocol
@_spi(Testing) import PercolatorStore
@testable import PercolatorCore

/// The persisted prompt queue (#148).
@Suite(.timeLimit(.minutes(1))) struct PromptQueueLogTests {
    private static let agent = AgentID(host: HostID(rawValue: "t"), local: "a1")
    private static let t0 = Date(timeIntervalSince1970: 1_792_000_000)

    private static func queue(paused: Bool = false) -> PromptQueue {
        PromptQueue(items: [QueuedPrompt(id: "q1", text: "one", queuedAt: t0), QueuedPrompt(id: "q2", text: "two", queuedAt: t0)], paused: paused)
    }

    @Test func aWrittenQueueReadsBackPausedBecauseItsDaemonIsGone() throws {
        let rows = try LogDatabase()
        defer { rows.remove() }
        let log = rows.queue
        try log.write(Self.queue(), for: Self.agent)
        let read = log.read(Self.agent)
        #expect(read.items == Self.queue().items)
        #expect(read.paused)
    }

    @Test func aQueueADrainHeldReadsBackAsStoredUntilTheNextWrite() throws {
        let rows = try LogDatabase()
        defer { rows.remove() }
        let log = rows.queue
        try log.write(Self.queue(), for: Self.agent, resume: true)
        #expect(log.read(Self.agent) == Self.queue())
        // A queue held paused stays paused.
        try log.write(Self.queue(paused: true), for: Self.agent, resume: true)
        #expect(log.read(Self.agent).paused)
        // Any later write drops the flag.
        try log.write(Self.queue(), for: Self.agent)
        #expect(log.read(Self.agent).paused)
    }

    @Test(arguments: [#""yes""#, "1", "false", "null"])
    func aResumeFlagThatIsNotTrueLoadsPaused(flag: String) throws {
        let rows = try LogDatabase()
        defer { rows.remove() }
        let log = rows.queue
        try log.write(Self.queue(), for: Self.agent)
        var text = try #require(try rows.database.queueRow(Self.agent))
        text.removeLast()
        try rows.database.seedQueueRow(Self.agent, of: LogDatabase.session, text + #","resume":\#(flag)}"#)
        let read = log.read(Self.agent)
        #expect(read.items == Self.queue().items)
        #expect(read.paused)
    }

    @Test func attachmentsSurviveAWriteAndRead() throws {
        let rows = try LogDatabase()
        defer { rows.remove() }
        let log = rows.queue
        let info = AttachmentInfo(id: AttachmentID(hashing: Data("a".utf8)), name: "a.txt", kind: .file, mimeType: "text/plain", size: 1)
        let attachments = [PromptAttachment(number: 2, id: info.id, info: info)]
        try log.write(PromptQueue(items: [QueuedPrompt(id: "q1", text: "one", queuedAt: Self.t0, attachments: attachments)]), for: Self.agent)
        #expect(log.read(Self.agent).items.first?.attachments == attachments)
    }

    @Test func aFileWithAHostileAttachmentKeepsTheItemWithoutIt() throws {
        let rows = try LogDatabase()
        defer { rows.remove() }
        let log = rows.queue
        let id = AttachmentID(hashing: Data("a".utf8))
        try log.write(PromptQueue(items: [QueuedPrompt(id: "q1", text: "one", queuedAt: Self.t0, attachments: [PromptAttachment(number: 1, id: id)])]), for: Self.agent)
        // The encoder writes "/" escaped.
        let hostile = try #require(try rows.database.queueRow(Self.agent)).replacingOccurrences(of: id.rawValue, with: "../../x")
        #expect(hostile.contains("../../x"))
        try rows.database.seedQueueRow(Self.agent, of: LogDatabase.session, hostile)
        let item = try #require(log.read(Self.agent).items.first)
        #expect(item.text == "one")
        #expect(item.attachments == [])
    }

    /// A full queue (20 items, 20 attachments each, names and MIME types at their limits, ids at their size) fits the read bound.
    @Test(arguments: ["a", "\""]) func aFullQueueWithMaximalAttachmentInfosPersistsAndReadsBack(character: String) throws {
        let rows = try LogDatabase()
        defer { rows.remove() }
        let log = rows.queue
        let name = String(repeating: character, count: AttachmentLimits.maxNameBytes)
        let mime = String(repeating: character == "a" ? "m" : "+", count: AttachmentLimits.maxMimeTypeBytes)
        let items = (0 ..< PromptQueue.maxItems).map { item in
            let attachments = (1 ... AttachmentLimits.maxPerPrompt).map { number in
                let id = AttachmentID(hashing: Data("\(item)-\(number)".utf8))
                let info = AttachmentInfo(id: id, name: name, kind: .file, mimeType: mime, size: Int64.max)
                return PromptAttachment(number: number, id: id, info: info)
            }
            return QueuedPrompt(id: String(repeating: "i", count: PromptQueue.maxIDBytes), text: String(repeating: "t", count: 1000), queuedAt: Self.t0, attachments: attachments)
        }
        try log.write(PromptQueue(items: items), for: Self.agent)
        let size = try #require(try rows.database.queueRow(Self.agent)).utf8.count
        #expect(size <= PromptQueueLog.maxReadBytes)
        let read = log.read(Self.agent)
        #expect(read.items.count == PromptQueue.maxItems)
        #expect(read.items.allSatisfy { $0.attachments?.count == AttachmentLimits.maxPerPrompt && $0.attachments?.allSatisfy { $0.info != nil } == true })
        #expect(read.items == items)
    }

    @Test func aMissingRowIsAnEmptyQueue() throws {
        let rows = try LogDatabase()
        defer { rows.remove() }
        #expect(rows.queue.read(Self.agent) == PromptQueue())
    }

    @Test(arguments: ["not json {", #"{"queue":{"items":"nope"}}"#, "[]", "{}"])
    func anUnreadableRowIsAnEmptyQueue(json: String) throws {
        let rows = try LogDatabase()
        defer { rows.remove() }
        try rows.database.seedQueueRow(Self.agent, of: LogDatabase.session, json)
        #expect(rows.queue.read(Self.agent) == PromptQueue())
    }

    @Test func anOversizedRowIsAnEmptyQueue() throws {
        let rows = try LogDatabase()
        defer { rows.remove() }
        try rows.database.seedQueueRow(Self.agent, of: LogDatabase.session, String(repeating: " ", count: PromptQueueLog.maxReadBytes + 1))
        #expect(rows.queue.read(Self.agent) == PromptQueue())
    }

    /// The fullest queue the daemon accepts (the item count, the text budget, every byte escaped in the file) loads whole.
    @Test func aFullQueueOfMaxSizeItemsLoadsWhole() throws {
        let rows = try LogDatabase()
        defer { rows.remove() }
        let log = rows.queue
        let perItem = PromptQueue.maxTotalTextBytes / PromptQueue.maxItems
        let items = (0..<PromptQueue.maxItems).map { index in
            QueuedPrompt(id: UUID().uuidString.lowercased(), text: String(repeating: "\u{01}", count: perItem - 1) + "\(index % 10)", queuedAt: Self.t0)
        }
        let full = PromptQueue(items: items)
        #expect(full.textBytes <= PromptQueue.maxTotalTextBytes)
        try log.write(full, for: Self.agent)
        let size = try #require(try rows.database.queueRow(Self.agent)).utf8.count
        // Escaped, it is bigger than the old 2 MiB limit, which would have read it as an empty queue.
        #expect(size > 2 * 1024 * 1024)
        #expect(size <= PromptQueueLog.maxReadBytes)
        let read = log.read(Self.agent)
        #expect(read.items == items)
        #expect(read.paused)
    }

    /// A hand-edited row with one item past the text budget loses that item only.
    @Test func anOverCapItemInAHandEditedFileIsDroppedAndTheOthersLoad() throws {
        let rows = try LogDatabase()
        defer { rows.remove() }
        let log = rows.queue
        let huge = String(repeating: "z", count: PromptQueue.maxTotalTextBytes + 1)
        let json = #"{"queue":{"items":["# + #"{"id":"q1","text":"one","queuedAt":"2026-10-30T10:00:00Z"},"#
            + #"{"id":"big","text":""# + huge + #"","queuedAt":"2026-10-30T10:00:00Z"},"#
            + #"{"id":"q2","text":"two","queuedAt":"2026-10-30T10:00:00Z"}],"paused":false}}"#
        try rows.database.seedQueueRow(Self.agent, of: LogDatabase.session, json)
        let read = log.read(Self.agent)
        #expect(read.items.map(\.id) == ["q1", "q2"])
        #expect(read.items.map(\.text) == ["one", "two"])
        #expect(read.paused)
    }

    @Test func writingAnEmptyQueueRemovesTheRow() throws {
        let rows = try LogDatabase()
        defer { rows.remove() }
        try rows.queue.write(Self.queue(), for: Self.agent)
        #expect(try rows.database.queueRow(Self.agent) != nil)
        try rows.queue.write(PromptQueue(paused: true), for: Self.agent)
        #expect(try rows.database.queueRow(Self.agent) == nil)
    }

    @Test func aFailedWriteThrowsAndKeepsTheStoredQueue() throws {
        let rows = try LogDatabase()
        defer { rows.remove() }
        try rows.queue.write(Self.queue(), for: Self.agent)
        try rows.database.failLogWrites("promptQueue")
        #expect(throws: (any Error).self) { try rows.queue.write(PromptQueue(items: [Self.queue().items[0]]), for: Self.agent) }
        #expect(rows.queue.read(Self.agent).items == Self.queue().items)
    }

    @Test func aQueueOfASessionThatIsNotStoredCannotBeWritten() throws {
        let rows = try LogDatabase()
        defer { rows.remove() }
        let orphan = PromptQueueLog(database: rows.database, session: SessionID(host: LogDatabase.host, local: "gone"))
        #expect(throws: (any Error).self) { try orphan.write(Self.queue(), for: Self.agent) }
    }

    @Test func removingTheSessionTakesItsQueue() throws {
        let rows = try LogDatabase()
        defer { rows.remove() }
        try rows.queue.write(Self.queue(), for: Self.agent)
        try rows.database.write { try $0.deleteSession(id: LogDatabase.session.description) }
        #expect(try rows.database.queueRow(Self.agent) == nil)
    }

    // MARK: Dispatch (#1002)

    private static let head = QueuedPrompt(id: "q0", text: "head", queuedAt: t0)

    @Test func aPromptBeingDispatchedStaysStoredAtTheHeadAndTheQueueLoadsPaused() throws {
        let rows = try LogDatabase()
        defer { rows.remove() }
        try rows.queue.write(PromptQueue(items: [Self.head] + Self.queue().items), for: Self.agent)
        // Even a drain's `resume` doesn't send a prompt that may already have reached the agent.
        try rows.queue.write(Self.queue(), for: Self.agent, resume: true, dispatching: Self.head)
        let read = rows.queue.read(Self.agent)
        #expect(read.items.map(\.id) == ["q0", "q1", "q2"])
        #expect(read.paused)
    }

    @Test func dequeuingRemovesThePromptOnceAndLaterWritesDoNotBringItBack() throws {
        let rows = try LogDatabase()
        defer { rows.remove() }
        try rows.queue.write(PromptQueue(items: [Self.head]), for: Self.agent)
        for _ in 0 ..< 2 {
            try rows.database.write { try $0.dequeuePrompt("q0", of: Self.agent, in: LogDatabase.session) }
        }
        #expect(try rows.database.queueRow(Self.agent) == nil)
        try rows.queue.write(Self.queue(), for: Self.agent, dispatching: Self.head)
        #expect(rows.queue.read(Self.agent).items.map(\.id) == ["q1", "q2"])
    }

    @Test func dequeuingKeepsTheOtherPromptsAndTheResumeFlag() throws {
        let rows = try LogDatabase()
        defer { rows.remove() }
        try rows.queue.write(Self.queue(), for: Self.agent, resume: true)
        try rows.database.write { try $0.dequeuePrompt("q1", of: Self.agent, in: LogDatabase.session) }
        #expect(rows.queue.read(Self.agent) == PromptQueue(items: [Self.queue().items[1]]))
    }

    @Test func theReferencedAttachmentsAreThoseOfTheStoredItems() throws {
        let rows = try LogDatabase()
        defer { rows.remove() }
        let id = AttachmentID(hashing: Data("a".utf8))
        #expect(try PromptQueueLog.attachments(queuedFor: Self.agent, in: rows.database).isEmpty)
        try rows.queue.write(
            PromptQueue(items: [QueuedPrompt(id: "q", text: "t", queuedAt: Self.t0, attachments: [PromptAttachment(number: 1, id: id)])]),
            for: Self.agent
        )
        #expect(try PromptQueueLog.attachments(queuedFor: Self.agent, in: rows.database) == [id])
    }
}
