import Foundation
import Testing
@testable import PercolatorCore

/// A session's name written into its Claude transcript as the `custom-title` line `/rename` writes (#835), so
/// `claude --resume` lists it.
@Suite(.timeLimit(.minutes(1))) struct ClaudeTranscriptTitleTests {
    static let id = "00000000-0000-4000-8000-0000000000aa"
    static let history = #"{"type":"user","message":{"role":"user","content":"hi"}}"# + "\n"

    private static func line(_ title: String) -> String {
        #"{"type":"custom-title","customTitle":"\#(title)","sessionId":"\#(id)"}"#
    }

    private static func transcript(_ temp: TempDir, _ text: String) throws -> URL {
        let url = temp.url.appending(path: "\(id).jsonl")
        try Data(text.utf8).write(to: url)
        return url
    }

    @Test func aTitleIsAppendedAsClaudesCustomTitleLine() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = try Self.transcript(temp, Self.history)
        #expect(ClaudeTranscriptTitle.ensure("Queue Row Actions (#596)", sessionID: Self.id, transcript: url))
        #expect(try String(contentsOf: url, encoding: .utf8) == Self.history + Self.line("Queue Row Actions (#596)") + "\n")
    }

    @Test func theLatestTitleAlreadySayingItWritesNothing() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let text = Self.history + Self.line("Old") + "\n" + Self.history + Self.line("Queue Rows") + "\n" + Self.history
        let url = try Self.transcript(temp, text)
        #expect(!ClaudeTranscriptTitle.ensure("Queue Rows", sessionID: Self.id, transcript: url))
        #expect(try String(contentsOf: url, encoding: .utf8) == text)
        // An older title that isn't the latest is written again.
        #expect(ClaudeTranscriptTitle.ensure("Old", sessionID: Self.id, transcript: url))
        #expect(ClaudeTranscriptTitle.latest(in: url) == "Old")
    }

    @Test func aTranscriptWithoutATrailingNewlineGetsOneFirst() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = try Self.transcript(temp, String(Self.history.dropLast()))
        #expect(ClaudeTranscriptTitle.ensure("T", sessionID: Self.id, transcript: url))
        #expect(try String(contentsOf: url, encoding: .utf8) == Self.history + Self.line("T") + "\n")
    }

    @Test func aTitleWithQuotesIsValidJSON() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = try Self.transcript(temp, Self.history)
        #expect(ClaudeTranscriptTitle.ensure(#"Fix "Open" \ Path"#, sessionID: Self.id, transcript: url))
        #expect(ClaudeTranscriptTitle.latest(in: url) == #"Fix "Open" \ Path"#)
    }

    @Test func aMissingOrLinkedTranscriptIsNeverWritten() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let missing = temp.url.appending(path: "\(Self.id).jsonl")
        #expect(!ClaudeTranscriptTitle.ensure("T", sessionID: Self.id, transcript: missing))
        #expect(!FileManager.default.fileExists(atPath: missing.path))
        let target = temp.url.appending(path: "elsewhere.txt")
        try Data("x\n".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: missing, withDestinationURL: target)
        #expect(!ClaudeTranscriptTitle.ensure("T", sessionID: Self.id, transcript: missing))
        #expect(try String(contentsOf: target, encoding: .utf8) == "x\n")
    }
}
