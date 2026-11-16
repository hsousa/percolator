import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// `ClaudeTranscripts.readRecent`/`readOlder` (#648): the newest part of a transcript starts at a real prompt, the
/// range before it reads back exactly as long as the file still holds it.
@Suite(.timeLimit(.minutes(1))) struct ClaudeRecentHistoryTests {
    typealias T = RecentFirstLoadTests

    static func write(_ data: Data) throws -> (temp: TempDir, url: URL) {
        let temp = try TempDir()
        let url = temp.url.appending(path: "t.jsonl")
        try data.write(to: url)
        return (temp, url)
    }

    @Test func aTranscriptWithinTheRecentPartIsReadWhole() throws {
        let (temp, url) = try Self.write(T.transcript(0 ..< 3))
        defer { temp.remove() }
        let read = ClaudeTranscripts.readRecent(of: url, recent: T.transcript(0 ..< 3).count)
        #expect(read.recent == T.transcript(0 ..< 3))
        #expect(read.older == nil)
    }

    @Test func theRecentPartStartsAtTheFirstPromptPastTheCut() throws {
        let whole = T.transcript(0 ..< 6)
        let (temp, url) = try Self.write(whole)
        defer { temp.remove() }
        // The cut falls inside turn 3 (its tool result and reply aren't prompts): the recent part starts at turn 4.
        let read = ClaudeTranscripts.readRecent(of: url, recent: T.transcript(4 ..< 6).count + 10)
        #expect(read.recent == T.transcript(4 ..< 6))
        let older = try #require(read.older)
        #expect(older == OlderHistory(start: 0, end: UInt64(T.transcript(0 ..< 4).count)))
        #expect(ClaudeTranscripts.readOlder(of: url, older) == T.transcript(0 ..< 4))
    }

    /// The cut a byte into turn 4's prompt: its tool call, result and reply aren't prompts, so the recent part is turn 5.
    @Test func linesPastTheCutThatArentPromptsAreSkipped() throws {
        let (temp, url) = try Self.write(T.transcript(0 ..< 6))
        defer { temp.remove() }
        let read = ClaudeTranscripts.readRecent(of: url, recent: T.transcript(4 ..< 6).count - 1)
        #expect(read.recent == T.transcript(5 ..< 6))
        #expect(read.older == OlderHistory(start: 0, end: UInt64(T.transcript(0 ..< 5).count)))
    }

    @Test func aTailWithoutAnyPromptIsReadWhole() throws {
        let data = ConversationRebuildTests.transcript((0 ..< 5).map { ConversationRebuildTests.assistant("a\($0)", id: "m\($0)", at: nil) })
        let (temp, url) = try Self.write(data)
        defer { temp.remove() }
        let read = ClaudeTranscripts.readRecent(of: url, recent: 20)
        #expect(read.recent == data)
        #expect(read.older == nil)
    }

    @Test func aLastTurnLongerThanTheRecentPartIsReadFromItsPrompt() throws {
        let (temp, url) = try Self.write(T.transcript(0 ..< 4))
        defer { temp.remove() }
        let read = ClaudeTranscripts.readRecent(of: url, recent: 20)
        #expect(read.recent == T.transcript(3 ..< 4))
        #expect(read.older == OlderHistory(start: 0, end: UInt64(T.transcript(0 ..< 3).count)))
    }

    @Test func aTailWithNoPromptPastItsFirstLineIsReadWhole() throws {
        let lines = [ConversationRebuildTests.user("only", at: nil)] + (0 ..< 5).map { ConversationRebuildTests.assistant("a\($0)", id: "m\($0)", at: nil) }
        let data = ConversationRebuildTests.transcript(lines)
        let (temp, url) = try Self.write(data)
        defer { temp.remove() }
        let read = ClaudeTranscripts.readRecent(of: url, recent: 20)
        #expect(read.recent == data)
        #expect(read.older == nil)
    }

    /// Past `readLimit`, the older part starts where `readTail` would (a whole line), not at the file's start.
    @Test func theOlderPartStartsAtTheReadLimit() throws {
        let whole = T.transcript(0 ..< 6)
        let (temp, url) = try Self.write(whole)
        defer { temp.remove() }
        let limit = T.transcript(2 ..< 6).count
        let read = ClaudeTranscripts.readRecent(of: url, limit: limit, recent: T.transcript(5 ..< 6).count)
        #expect(read.recent == T.transcript(5 ..< 6))
        let older = try #require(read.older)
        #expect(older.start == UInt64(T.transcript(0 ..< 2).count))
        #expect(ClaudeTranscripts.readOlder(of: url, older) == T.transcript(2 ..< 5))
    }

    @Test func anOlderRangeTheFileNoLongerHoldsReadsNothing() throws {
        let whole = T.transcript(0 ..< 6)
        let (temp, url) = try Self.write(whole)
        defer { temp.remove() }
        let older = OlderHistory(start: UInt64(T.transcript(0 ..< 1).count), end: UInt64(T.transcript(0 ..< 4).count))
        #expect(ClaudeTranscripts.readOlder(of: url, older) == T.transcript(1 ..< 4))
        // Not at line boundaries: one byte off at either end.
        #expect(ClaudeTranscripts.readOlder(of: url, OlderHistory(start: older.start + 1, end: older.end)) == nil)
        #expect(ClaudeTranscripts.readOlder(of: url, OlderHistory(start: older.start, end: older.end - 1)) == nil)
        #expect(ClaudeTranscripts.readOlder(of: url, OlderHistory(start: older.end, end: older.end)) == nil)
        // Shorter than the range, or gone.
        try T.transcript(0 ..< 2).write(to: url)
        #expect(ClaudeTranscripts.readOlder(of: url, older) == nil)
        #expect(ClaudeTranscripts.readOlder(of: temp.url.appending(path: "missing.jsonl"), older) == nil)
    }
}
