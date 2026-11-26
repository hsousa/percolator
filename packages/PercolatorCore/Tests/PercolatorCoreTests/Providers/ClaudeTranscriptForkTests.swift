import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// The daemon's own Claude transcript fork (#147), on the recorded `transcript-interrupt-then-deny` fixture. Edge-case
/// lines (sidechain, meta, non-JSON) are built inline here, never added as fixture files.
@Suite(.timeLimit(.minutes(1))) struct ClaudeTranscriptForkTests {
    static let toolUseReply = "msg_011Cg6XSzGRh7kLqZ2Q8SbZC"
    static let middleReply = "msg_011Cg6XT8Ykh5nna55ntQAhe"
    static let lastReply = "msg_011Cg6XTccxGtDJuywmcELpB"
    static let newID = "00000000-0000-4000-8000-0000000000f1"

    static func fixtureLines() throws -> [Data] {
        ClaudeTranscriptFork.lines(of: try Data(contentsOf: ClaudeFixtures.url("transcript-interrupt-then-deny")))
    }

    static func objects(_ data: Data) -> [[String: Any]?] {
        ClaudeTranscriptFork.lines(of: data).map { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
    }

    func destination(_ temp: TempDir, branch: String? = "fork-branch") -> ClaudeTranscriptFork.Destination {
        ClaudeTranscriptFork.Destination(
            sessionID: Self.newID, cwd: URL(fileURLWithPath: "/work/fork", isDirectory: true), branch: branch,
            configDirectory: temp.url.appending(path: "claude", directoryHint: .isDirectory)
        )
    }

    /// Writes `lines` as a transcript in `temp` and returns its URL.
    func source(_ lines: [Data], in temp: TempDir) throws -> URL {
        let url = temp.url.appending(path: "source.jsonl")
        try Data(lines.map { $0 + Data("\n".utf8) }.joined()).write(to: url)
        return url
    }

    // MARK: Cut

    @Test func aMiddleTurnIsCutAtTheNextRealPrompt() throws {
        #expect(ClaudeTranscriptFork.cut(try Self.fixtureLines(), messageID: Self.middleReply, turnOpen: false) == .keep(14))
    }

    @Test func toolResultsDontEndTheTurn() throws {
        // The tool_use reply is followed by a tool_result user line and the turn's text reply: the cut is the same.
        #expect(ClaudeTranscriptFork.cut(try Self.fixtureLines(), messageID: Self.toolUseReply, turnOpen: false) == .keep(14))
    }

    @Test func theLastFinishedTurnKeepsEverything() throws {
        #expect(ClaudeTranscriptFork.cut(try Self.fixtureLines(), messageID: Self.lastReply, turnOpen: false) == .keep(19))
    }

    @Test func theOpenLastTurnIsRefusedButEarlierTurnsStillCut() throws {
        let lines = try Self.fixtureLines()
        #expect(ClaudeTranscriptFork.cut(lines, messageID: Self.lastReply, turnOpen: true) == .open)
        #expect(ClaudeTranscriptFork.cut(lines, messageID: Self.middleReply, turnOpen: true) == .keep(14))
    }

    @Test func anUnknownIDIsNotFound() throws {
        #expect(ClaudeTranscriptFork.cut(try Self.fixtureLines(), messageID: "msg_nope", turnOpen: false) == .notFound)
        #expect(ClaudeTranscriptFork.cut([], messageID: Self.middleReply, turnOpen: false) == .notFound)
    }

    @Test func sidechainAndMetaLinesNeverCutAndStayInThePrefix() throws {
        var lines = try Self.fixtureLines()
        let side = Data(ConversationRebuildTests.prompt("side", mode: nil, sidechain: true).utf8)
        let sideReply = Data(ConversationRebuildTests.reply("Side", id: "msg_side", model: "m", effort: nil, sidechain: true).utf8)
        let meta = Data(#"{"type":"user","isMeta":true,"sessionId":"x","message":{"role":"user","content":"caveat"}}"#.utf8)
        lines.insert(contentsOf: [side, sideReply, meta], at: 13)
        #expect(ClaudeTranscriptFork.cut(lines, messageID: Self.middleReply, turnOpen: false) == .keep(17))
    }

    @Test func realPromptsAreStringsOrArraysWithATextBlock() {
        #expect(ClaudeTranscriptFork.isRealPrompt(["type": "user", "message": ["content": "hi"]]))
        #expect(ClaudeTranscriptFork.isRealPrompt(["type": "user", "message": ["content": [["type": "text", "text": "hi"]]]]))
        #expect(!ClaudeTranscriptFork.isRealPrompt(["type": "user", "message": ["content": [["type": "tool_result"]]]]))
        #expect(!ClaudeTranscriptFork.isRealPrompt(["type": "user", "isSidechain": true, "message": ["content": "hi"]]))
        #expect(!ClaudeTranscriptFork.isRealPrompt(["type": "user", "isMeta": true, "message": ["content": "hi"]]))
        #expect(!ClaudeTranscriptFork.isRealPrompt(["type": "assistant", "message": ["content": "hi"]]))
        #expect(!ClaudeTranscriptFork.isRealPrompt(["type": "user", "message": ["content": []]]))
        #expect(!ClaudeTranscriptFork.isRealPrompt(["type": "user"]))
    }

    @Test func anImageFirstPromptWithATextBlockCuts() throws {
        var lines = try Self.fixtureLines()
        lines.insert(Data(#"{"type":"user","message":{"role":"user","content":[{"type":"image","source":{}},{"type":"text","text":"look"}]}}"#.utf8), at: 14)
        #expect(ClaudeTranscriptFork.cut(lines, messageID: Self.middleReply, turnOpen: false) == .keep(14))
    }

    @Test func localCommandOutputIsNotAPromptButAToolResultLedLineWithTextIs() {
        let output = "<local-command-stdout>ok</local-command-stdout>"
        #expect(!ClaudeTranscriptFork.isRealPrompt(["type": "user", "message": ["content": output]]))
        #expect(!ClaudeTranscriptFork.isRealPrompt(["type": "user", "message": ["content": [["type": "text", "text": output]]]]))
        // `ClaudeAdapter.user` shows the text of a `[tool_result, text]` line as a prompt, so the fork cuts there too.
        let led: [[String: Any]] = [["type": "tool_result", "tool_use_id": "t"], ["type": "text", "text": "hi"]]
        #expect(ClaudeTranscriptFork.isRealPrompt(["type": "user", "message": ["content": led]]))
    }

    /// Every line shape the fork may meet: it is a prompt exactly when the transcript adapter shows a top-level prompt row
    /// for it, so the UI's fork points (a reply before a prompt row) and the daemon's cut agree.
    @Test func isRealPromptAgreesWithTheAdapterOnEveryLineShape() {
        let lines = [
            #"{"type":"user","message":{"role":"user","content":"hi"}}"#,
            #"{"type":"user","message":{"role":"user","content":""}}"#,
            #"{"type":"user","message":{"role":"user","content":"<local-command-stdout>ok</local-command-stdout>"}}"#,
            #"{"type":"user","message":{"role":"user","content":"<command-name>/model</command-name><command-args>opus</command-args>"}}"#,
            #"{"type":"user","message":{"role":"user","content":[{"type":"text","text":"hi"}]}}"#,
            #"{"type":"user","message":{"role":"user","content":[{"type":"image","source":{}},{"type":"text","text":"look"}]}}"#,
            #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t","content":"x"}]}}"#,
            #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t","content":"x"},{"type":"text","text":"also"}]}}"#,
            #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t","content":"x"},{"type":"text","text":"<local-command-stderr>e</local-command-stderr>"}]}}"#,
            #"{"type":"user","message":{"role":"user","content":[{"type":"text","text":"[Request interrupted by user]"}]}}"#,
            #"{"type":"user","message":{"role":"user","content":[]}}"#,
            #"{"type":"user","origin":{"kind":"task-notification","producer":"session-task"},"message":{"role":"user","content":"<task-notification>\n<status>completed</status>\n<summary>s</summary>\n</task-notification>"}}"#,
            #"{"type":"user","origin":{"kind":"task-notification"},"message":{"role":"user","content":"done"}}"#,
            #"{"type":"user","message":{"role":"user","content":"<task-notification>\n<status>completed</status>\n</task-notification>"}}"#,
            #"{"type":"user","message":{"role":"user","content":[{"type":"text","text":"<task-notification><status>failed</status></task-notification>"}]}}"#,
            #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t","content":"x"},{"type":"text","text":"<task-notification></task-notification>"}]}}"#,
            #"{"type":"user","message":{"role":"user","content":"Why does <task-notification> show?"}}"#,
            #"{"type":"user","message":{"role":"user","content":"<system-reminder>x</system-reminder>"}}"#,
            #"{"type":"user","message":{"role":"user","content":[{"type":"text","text":"<system-reminder>x</system-reminder>"}]}}"#,
            #"{"type":"user","message":{"role":"user","content":"<system-reminder>a</system-reminder> words <system-reminder>b</system-reminder>"}}"#,
            #"{"type":"user","message":{"role":"user","content":"<my-note>x</my-note>"}}"#,
            #"{"type":"user","isSidechain":true,"message":{"role":"user","content":"sub"}}"#,
            #"{"type":"user","isMeta":true,"message":{"role":"user","content":"caveat"}}"#,
            #"{"type":"user","isMeta":true,"sourceToolUseID":"toolu_1","message":{"role":"user","content":[{"type":"text","text":"Base directory for this skill: /w\n\n# Skill"}]}}"#,
            #"{"type":"user","isCompactSummary":true,"message":{"role":"user","content":"This session is being continued"}}"#,
            #"{"type":"system","subtype":"compact_boundary","content":"Conversation compacted","compactMetadata":{"trigger":"manual"}}"#,
            #"{"type":"system","subtype":"local_command","content":"/plugin install x"}"#,
            #"{"type":"system","subtype":"local_command","content":"<local-command-stdout>ok</local-command-stdout>"}"#,
            #"{"type":"system","subtype":"local_command","isSidechain":true,"content":"/plugin"}"#,
            #"{"type":"system","subtype":"informational","content":"note"}"#,
            #"{"type":"assistant","message":{"id":"m","role":"assistant","content":[{"type":"text","text":"a"}]}}"#,
            #"{"type":"queue-operation","operation":"enqueue","content":"next"}"#,
        ]
        for line in lines {
            var adapter = ClaudeAdapter(mode: .transcript)
            let shown = adapter.decode(Data(line.utf8)).contains { output in
                if case let .event(.userMessage(message)) = output { message.parentToolUseID == nil } else { false }
            }
            let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] ?? [:]
            #expect(ClaudeTranscriptFork.isRealPrompt(object) == shown, "\(line)")
        }
    }

    @Test func aTaskNotificationLineIsNotAForkPoint() throws {
        let notifications = [
            #"{"type":"user","sessionId":"x","origin":{"kind":"task-notification","producer":"session-task"},"message":{"role":"user","content":"<task-notification>\n<status>completed</status>\n<summary>s</summary>\n</task-notification>"}}"#,
            #"{"type":"user","sessionId":"x","message":{"role":"user","content":"<task-notification>\n<status>completed</status>\n</task-notification>"}}"#,
            #"{"type":"user","sessionId":"x","message":{"role":"user","content":"<system-reminder>x</system-reminder>"}}"#,
        ]
        for notification in notifications {
            var lines = try Self.fixtureLines()
            lines.insert(Data(notification.utf8), at: 14)
            // The cut stays at the prompt that followed, now one line later.
            #expect(ClaudeTranscriptFork.cut(lines, messageID: Self.middleReply, turnOpen: false) == .keep(15), "\(notification)")
        }
    }

    @Test func aBareSlashCommandSystemLineCutsLikeAPrompt() throws {
        var lines = try Self.fixtureLines()
        lines.insert(Data(#"{"type":"system","subtype":"local_command","content":"/plugin","sessionId":"x"}"#.utf8), at: 14)
        #expect(ClaudeTranscriptFork.cut(lines, messageID: Self.middleReply, turnOpen: false) == .keep(14))
    }

    // MARK: Torn last line

    @Test func aTornLastLineIsDroppedButAWholeOneWithoutNewlineIsKept() throws {
        let torn = Data(#"{"type":"user","message":{"role":"user","content":"hal"#.utf8)
        let whole = Data(#"{"type":"user","message":{"role":"user","content":"whole"}}"#.utf8)
        let fixture = try Data(contentsOf: ClaudeFixtures.url("transcript-interrupt-then-deny"))
        let count = try Self.fixtureLines().count
        #expect(ClaudeTranscriptFork.lines(of: fixture + torn).count == count)
        #expect(ClaudeTranscriptFork.lines(of: fixture + whole).count == count + 1)
        // A line that doesn't parse but ends with its newline is the CLI's, not a torn write: it stays.
        #expect(ClaudeTranscriptFork.lines(of: fixture + torn + Data("\n".utf8)).count == count + 1)

        let temp = try TempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "source.jsonl")
        try (fixture + torn).write(to: url)
        let forked = try ClaudeTranscriptFork.fork(source: url, messageID: Self.lastReply, turnOpen: false, destination: destination(temp))
        #expect(!(try String(contentsOf: forked, encoding: .utf8)).contains("hal"))
        #expect(Self.objects(try Data(contentsOf: forked)).allSatisfy { $0 != nil })
    }

    // MARK: Queue operations

    @Test func aKeptEnqueueWhoseDequeueWasCutIsDropped() throws {
        // The dropped prompt was queued mid-turn: its enqueue sits inside the kept turn, its dequeue right before the prompt.
        var lines = try Self.fixtureLines()
        let enqueue = lines.remove(at: 14)
        lines.insert(enqueue, at: 10)
        #expect(ClaudeTranscriptFork.cut(lines, messageID: Self.middleReply, turnOpen: false) == .keep(15))
        let temp = try TempDir()
        defer { temp.remove() }
        let url = try ClaudeTranscriptFork.fork(
            source: try source(lines, in: temp), messageID: Self.middleReply, turnOpen: false, destination: destination(temp)
        )
        let queue = Self.objects(try Data(contentsOf: url)).compactMap { $0 }.filter { $0["type"] as? String == "queue-operation" }
        #expect(queue.map { $0["operation"] as? String } == ["enqueue", "dequeue", "enqueue", "dequeue"])
        #expect(!(try String(contentsOf: url, encoding: .utf8)).contains("What file did I ask"))
    }

    @Test func matchedQueuePairsAreAllKept() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = try ClaudeTranscriptFork.fork(
            source: ClaudeFixtures.url("transcript-interrupt-then-deny"), messageID: Self.lastReply, turnOpen: false, destination: destination(temp)
        )
        let queue = Self.objects(try Data(contentsOf: url)).compactMap { $0 }.filter { $0["type"] as? String == "queue-operation" }
        #expect(queue.map { $0["operation"] as? String } == ["enqueue", "dequeue", "enqueue", "dequeue", "enqueue", "dequeue"])
        let kept = ClaudeTranscriptFork.droppingUnmatchedEnqueues([
            Data(#"{"type":"queue-operation","operation":"enqueue","content":"a"}"#.utf8),
            Data(#"{"type":"queue-operation","operation":"enqueue","content":"b"}"#.utf8),
            Data(#"{"type":"queue-operation","operation":"remove"}"#.utf8),
        ])
        // In order: the remove matches "a"; "b" never left the queue in the kept prefix.
        #expect(kept.map { String(decoding: $0, as: UTF8.self) }.contains { $0.contains(#""b""#) } == false)
        #expect(kept.count == 2)
    }

    @Test func theCutMovesBackOverTheDroppedPromptsQueueLines() throws {
        let lines = try Self.fixtureLines()
        // Fixture lines 14-15 are the enqueue/dequeue of the dropped prompt.
        #expect(ClaudeTranscriptFork.cut(lines, messageID: Self.middleReply, turnOpen: false) == .keep(14))
        let temp = try TempDir()
        defer { temp.remove() }
        let url = try ClaudeTranscriptFork.fork(
            source: ClaudeFixtures.url("transcript-interrupt-then-deny"), messageID: Self.middleReply, turnOpen: false, destination: destination(temp)
        )
        let queue = Self.objects(try Data(contentsOf: url)).compactMap { $0 }.filter { $0["type"] as? String == "queue-operation" }
        // Earlier turns keep their enqueue/dequeue pairs; the dropped prompt's text isn't in the fork.
        #expect(queue.map { $0["operation"] as? String } == ["enqueue", "dequeue", "enqueue", "dequeue"])
        #expect(!(try String(contentsOf: url, encoding: .utf8)).contains("What file did I ask"))
    }

    @Test func aSidechainLineIsNeverTheCarrier() throws {
        var lines = try Self.fixtureLines()
        lines.insert(Data(ConversationRebuildTests.reply("Side", id: "msg_side", model: "m", effort: nil, sidechain: true).utf8), at: 13)
        #expect(ClaudeTranscriptFork.cut(lines, messageID: "msg_side", turnOpen: false) == .notFound)
    }

    // MARK: Fork

    @Test func aForkRewritesEveryKeptLineAndDropsLastPrompt() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let target = destination(temp)
        let url = try ClaudeTranscriptFork.fork(
            source: ClaudeFixtures.url("transcript-interrupt-then-deny"), messageID: Self.middleReply, turnOpen: false, destination: target
        )
        #expect(url == target.url)
        #expect(url.path.hasSuffix("/projects/-work-fork/\(Self.newID).jsonl"))
        let objects = Self.objects(try Data(contentsOf: url)).compactMap { $0 }
        // Lines 0..<14 minus the three last-prompt lines (3, 11, 13).
        #expect(objects.count == 11)
        #expect(objects.allSatisfy { $0["type"] as? String != "last-prompt" })
        #expect(objects.allSatisfy { $0["sessionId"] as? String == Self.newID })
        for object in objects where object["type"] as? String == "user" || object["type"] as? String == "assistant" {
            #expect(object["cwd"] as? String == "/work/fork")
            #expect(object["gitBranch"] as? String == "fork-branch")
        }
        // Keys are only rewritten, never added.
        for object in objects where object["type"] as? String == "queue-operation" {
            #expect(object["cwd"] == nil && object["gitBranch"] == nil)
        }
        let ids = objects.compactMap { ($0["message"] as? [String: Any])?["id"] as? String }
        #expect(ids.last == Self.middleReply)
        #expect(!ids.contains(Self.lastReply))
    }

    @Test func aForkOfTheLastTurnKeepsItAll() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = try ClaudeTranscriptFork.fork(
            source: ClaudeFixtures.url("transcript-interrupt-then-deny"), messageID: Self.lastReply, turnOpen: false, destination: destination(temp)
        )
        #expect(Self.objects(try Data(contentsOf: url)).count == 15)
    }

    @Test func aNilBranchLeavesGitBranchAsItWas() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = try ClaudeTranscriptFork.fork(
            source: ClaudeFixtures.url("transcript-interrupt-then-deny"), messageID: Self.middleReply, turnOpen: false,
            destination: destination(temp, branch: nil)
        )
        let branches = Self.objects(try Data(contentsOf: url)).compactMap { $0?["gitBranch"] as? String }
        #expect(!branches.isEmpty && branches.allSatisfy { $0 == "main" })
    }

    @Test func nonJSONLinesPassThroughInsideThePrefixOnly() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        var lines = try Self.fixtureLines()
        lines.insert(Data("not json {".utf8), at: 17) // after the cut: dropped
        lines.insert(Data("not json {".utf8), at: 8) // inside the prefix: copied as is
        let url = try ClaudeTranscriptFork.fork(
            source: try source(lines, in: temp), messageID: Self.middleReply, turnOpen: false, destination: destination(temp)
        )
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.components(separatedBy: "\n").filter { $0 == "not json {" }.count == 1)
    }

    @Test func aLineJSONSerializationCantParseStillGetsTheNewIdentity() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        var lines = try Self.fixtureLines()
        let stale = #"{"type":"user","isSidechain":true,"sessionId":"old-id","cwd":"/old/dir","gitBranch":"old-branch","message":{"content":"\ud800"}}"#
        lines.insert(Data(stale.utf8), at: 8)
        let url = try ClaudeTranscriptFork.fork(
            source: try source(lines, in: temp), messageID: Self.middleReply, turnOpen: false, destination: destination(temp)
        )
        let text = try String(contentsOf: url, encoding: .utf8)
        let kept = try #require(text.components(separatedBy: "\n").first { $0.contains(#"\ud800"#) })
        #expect(kept == #"{"type":"user","isSidechain":true,"sessionId":"\#(Self.newID)","cwd":"/work/fork","gitBranch":"fork-branch","message":{"content":"\ud800"}}"#)
        #expect(!text.contains("old-id"))
    }

    @Test func theRewrittenCwdIsTheCanonicalPathTheFolderIsNamedBy() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let real = temp.url.appending(path: "real", directoryHint: .isDirectory)
        let link = temp.url.appending(path: "link", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        var target = destination(temp)
        target.cwd = link
        let url = try ClaudeTranscriptFork.fork(
            source: ClaudeFixtures.url("transcript-interrupt-then-deny"), messageID: Self.middleReply, turnOpen: false, destination: target
        )
        let expected = real.canonicalized.path
        #expect(expected != link.path)
        #expect(url.path.contains("/projects/\(ClaudeTranscripts.folderName(forWorkspace: real))/"))
        let cwds = Self.objects(try Data(contentsOf: url)).compactMap { $0?["cwd"] as? String }
        #expect(!cwds.isEmpty && cwds.allSatisfy { $0 == expected })
    }

    @Test func keptLinesAreOtherwiseUnchanged() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = try ClaudeTranscriptFork.fork(
            source: ClaudeFixtures.url("transcript-interrupt-then-deny"), messageID: Self.middleReply, turnOpen: false, destination: destination(temp)
        )
        let source = try Self.fixtureLines().prefix(14).compactMap { line in
            (try? JSONSerialization.jsonObject(with: line)) as? [String: Any]
        }.filter { $0["type"] as? String != "last-prompt" }
        let kept = Self.objects(try Data(contentsOf: url)).compactMap { $0 }
        #expect(kept.count == source.count)
        for (old, new) in zip(source, kept) {
            #expect(old["uuid"] as? String == new["uuid"] as? String)
            #expect(old["parentUuid"] as? String == new["parentUuid"] as? String)
            #expect(NSDictionary(dictionary: old["message"] as? [String: Any] ?? [:]).isEqual(to: new["message"] as? [String: Any] ?? [:]))
            #expect(old["type"] as? String == new["type"] as? String)
        }
    }

    @Test func refusalsWriteNothing() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let target = destination(temp)
        let fixture = ClaudeFixtures.url("transcript-interrupt-then-deny")
        #expect(throws: ClaudeTranscriptFork.Failure.messageNotFound) {
            try ClaudeTranscriptFork.fork(source: fixture, messageID: "msg_nope", turnOpen: false, destination: target)
        }
        #expect(throws: ClaudeTranscriptFork.Failure.turnOpen) {
            try ClaudeTranscriptFork.fork(source: fixture, messageID: Self.lastReply, turnOpen: true, destination: target)
        }
        #expect(throws: ClaudeTranscriptFork.Failure.unreadable) {
            try ClaudeTranscriptFork.fork(
                source: temp.url.appending(path: "missing.jsonl"), messageID: Self.middleReply, turnOpen: false, destination: target
            )
        }
        #expect(!FileManager.default.fileExists(atPath: target.url.path))
    }

    @Test func aFailedWriteLeavesNoPartialFile() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let target = destination(temp)
        #expect(throws: CocoaError.self) {
            try ClaudeTranscriptFork.fork(
                source: ClaudeFixtures.url("transcript-interrupt-then-deny"), messageID: Self.middleReply, turnOpen: false,
                destination: target, write: { data, url in
                    try data.prefix(10).write(to: url)
                    throw CocoaError(.fileWriteOutOfSpace)
                }
            )
        }
        #expect(!FileManager.default.fileExists(atPath: target.url.path))
        let folder = target.url.deletingLastPathComponent()
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).isEmpty)
    }
}
