import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #1439: the transcript row gallery draws every archetype in every state, from the demo home's events.
@MainActor @Suite(.timeLimit(.minutes(1))) struct TranscriptGalleryTests {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    static func covered(_ entries: [TranscriptGallery.Entry]) -> [String: [String]] {
        var covered: [String: [String]] = [:]
        for entry in entries {
            for key in entry.rows.reduce(into: Set<String>(), { $0.formUnion(TranscriptGallery.keys(of: $1)) }) {
                covered[key, default: []].append(entry.name)
            }
        }
        return covered
    }

    /// Every key has a fixture drawing it, and nothing draws a key the list lacks (a new state needs its key).
    @Test func theFixturesDrawEveryKeyAndOnlyListedOnes() {
        let covered = Self.covered(TranscriptGallery.entries(now: Self.now))
        let coverage = Set(TranscriptGallery.coverage)
        #expect(TranscriptGallery.coverage.count == coverage.count, "a key is listed twice")
        let missing = coverage.subtracting(covered.keys).sorted(), unlisted = Set(covered.keys).subtracting(coverage).sorted()
        #expect(missing.isEmpty, "keys no fixture draws: \(missing)")
        #expect(unlisted.isEmpty, "drawn but not listed: \(unlisted)")
    }

    /// Each `TranscriptRow` case is in some fixture (`keys(of:)` is exhaustive, so a new case also needs a branch).
    @Test func everyRowCaseIsInAFixture() {
        func name(_ row: TranscriptRow) -> String {
            String(String(describing: row).prefix { $0 != "(" })
        }
        let cases = Set(TranscriptGallery.entries(now: Self.now).flatMap(\.rows).map(name))
        // No top-level thought rows since #1508: thoughts are steps of a group (or the live slot).
        #expect(cases == ["prompt", "text", "tool", "toolGroup", "turn", "exit", "agentExit", "notice",
                          "agentNotice", "queued", "sending", "activity", "todos", "pendingQuestion", "turnFold", "turnGallery",
                          "quickReply"])
    }

    /// Fixtures are the demo home's sessions: one entry per sample, by name, before what the gallery adds.
    @Test func fixturesAreTheDemoHomesSamples() {
        let samples = TranscriptGallerySamples.samples(now: Self.now).map(\.name)
        let entries = TranscriptGallery.entries(now: Self.now).map(\.name)
        #expect(Array(entries.prefix(samples.count)) == samples)
        #expect(Set(entries).count == entries.count)
        #expect(entries.dropFirst(samples.count).allSatisfy { $0.hasPrefix("client: ") || $0.hasPrefix("waiting: ") })
        for entry in TranscriptGallery.entries(now: Self.now) {
            #expect(Set(entry.rows.map(\.id)).count == entry.rows.count, "\(entry.name): row ids repeat")
        }
    }

    /// The classifier reads each state from the row, not the fixture's name.
    @Test func keysFollowTheRowsState() {
        let tool = ToolRow(id: "t", name: "Bash", input: .null, result: nil, children: [])
        #expect(TranscriptGallery.keys(of: .tool(tool)) == ["line.tool.running"])
        let denied = ToolRow(id: "t", name: "Bash", input: .null, result: nil, children: [],
                             denial: AgentNotice(level: .warning, text: "no"), decision: .denied)
        #expect(TranscriptGallery.keys(of: .tool(denied)) == ["line.tool.denied", "line.tool.decision"])
        // A call its turn ended without a result: a state of its own (a question's is "Not answered").
        let skipped = ToolRow(id: "q", name: "AskUserQuestion", input: .null, result: nil, children: [], isAbandoned: true)
        #expect(TranscriptGallery.keys(of: .tool(skipped)) == ["line.tool.abandoned", "card.questionRecord.unanswered"])
        let limit = TurnResult(isError: true, subtype: "error", text: nil, durationMs: 1, costUSD: nil, hitLimit: true)
        #expect(TranscriptGallery.keys(of: .turn(id: "l", limit)) == ["line.turn.limit"])
        #expect(TranscriptGallery.keys(of: .text(id: "x", text: "```\na\n```", isStreaming: true)) == ["prose.streaming", "content.code"])
        #expect(TranscriptGallery.keys(of: .queued(QueuedPrompt(id: "q", text: "q", queuedAt: Self.now), paused: true))
            == ["prompt.queued.paused"])
    }
}
