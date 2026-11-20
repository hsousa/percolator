import Foundation
import Testing
@testable import PercolatorProtocol

/// #824: how often each slash command runs on a host (a decayed count per provider and name), recorded by
/// `slashCommands.used`, carried by `Snapshot.slashCommandUsage` and the `slashCommandUsage` event.
@Suite(.timeLimit(.minutes(1))) struct SlashCommandUsageWireTests {
    private static let day: TimeInterval = 86_400

    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(json.utf8))
    }

    @Test func theRequestIsPinnedByGoldenJSON() throws {
        let envelope = Envelope.request(id: 7, .slashCommandUsed(SlashCommandUsedParams(provider: .claude, name: "ptr:issue")))
        let text = try json(envelope)
        #expect(text == #"{"id":7,"method":"slashCommands.used","params":{"name":"ptr:issue","provider":"claude"},"type":"req"}"#)
        #expect(try decode(Envelope.self, text) == envelope)
    }

    @Test func paramsWithoutANameFailToDecode() {
        let text = #"{"id":7,"method":"slashCommands.used","params":{"provider":"claude"},"type":"req"}"#
        #expect(throws: DecodingError.self) { try decode(Envelope.self, text) }
    }

    @Test func theEventIsPinnedByGoldenJSON() throws {
        let use = SlashCommandUse(score: 2.5, at: Date(timeIntervalSince1970: 0.25))
        let envelope = Envelope.event(SequencedEvent(seq: 3, event: .slashCommandUsageUpdated(provider: .claude, usage: ["review": use])))
        let text = try json(envelope)
        #expect(text == #"{"event":"slashCommandUsage","payload":{"provider":"claude","usage":{"review":{"at":"1970-01-01T00:00:00.250Z","score":2.5}}},"seq":3,"type":"evt"}"#)
        #expect(try decode(Envelope.self, text) == envelope)
    }

    @Test func malformedEntriesDropThemselvesOnly() throws {
        let payload = #"{"provider":"claude","usage":{"ok":{"at":"1970-01-01T00:00:00Z","score":1},"bad":{"score":"x"},"neg":{"at":"1970-01-01T00:00:00Z","score":-1},"":{"at":"1970-01-01T00:00:00Z","score":1}}}"#
        let event = try decode(ProviderSlashCommandUsage.self, payload).event
        #expect(event == .slashCommandUsageUpdated(provider: .claude, usage: ["ok": SlashCommandUse(score: 1, at: Date(timeIntervalSince1970: 0))]))
    }

    @Test func aUsageThatIsNoMapReadsEmpty() throws {
        let event = try decode(ProviderSlashCommandUsage.self, #"{"provider":"claude","usage":[1]}"#).event
        #expect(event == .slashCommandUsageUpdated(provider: .claude, usage: [:]))
    }

    @Test func theSnapshotOmitsAnEmptyUsageAndDecodesItTolerantly() throws {
        let empty = Snapshot(projects: [], sessions: [])
        #expect(!(try json(empty)).contains("slashCommandUsage"))
        let use = SlashCommandUse(score: 1, at: Date(timeIntervalSince1970: 0))
        let with = Snapshot(projects: [], sessions: [], slashCommandUsage: [.claude: ["review": use]])
        #expect(try decode(Snapshot.self, try json(with)).slashCommandUsage == [.claude: ["review": use]])
        let older = try decode(Snapshot.self, #"{"projects":[],"sessions":[]}"#)
        #expect(older.slashCommandUsage.isEmpty)
        let hostile = try decode(Snapshot.self, #"{"projects":[],"sessions":[],"slashCommandUsage":"x"}"#)
        #expect(hostile.slashCommandUsage.isEmpty, "a bad value never costs the welcome")
        let mixed = try decode(Snapshot.self, #"{"projects":[],"sessions":[],"slashCommandUsage":{"claude":{"a":{"score":1,"at":"1970-01-01T00:00:00Z"},"b":7},"codex":3}}"#)
        #expect(mixed.slashCommandUsage == [.claude: ["a": use]])
    }

    @Test func theScoreHalvesEveryHalfLife() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let use = SlashCommandUse(score: 8, at: start)
        #expect(use.score(at: start) == 8)
        #expect(abs(use.score(at: start.addingTimeInterval(SlashCommandUse.halfLife)) - 4) < 1e-9)
        #expect(abs(use.score(at: start.addingTimeInterval(2 * SlashCommandUse.halfLife)) - 2) < 1e-9)
        #expect(use.score(at: start.addingTimeInterval(-Self.day)) == 8, "a clock set back never inflates it")
        #expect(SlashCommandUse.halfLife == 14 * Self.day)
    }

    @Test func recordingAddsOneToTheDecayedScoreAndStampsNow() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let first = SlashCommandUse.recorded(nil, at: start)
        #expect(first == SlashCommandUse(score: 1, at: start))
        let later = start.addingTimeInterval(SlashCommandUse.halfLife)
        let second = SlashCommandUse.recorded(first, at: later)
        #expect(abs(second.score - 1.5) < 1e-9)
        #expect(second.at == later)
    }

    @Test func aRecentHabitOutranksAnOldOne() {
        let now = Date(timeIntervalSince1970: 10_000_000)
        var old: SlashCommandUse?
        for _ in 0..<10 { old = SlashCommandUse.recorded(old, at: now.addingTimeInterval(-90 * Self.day)) }
        var recent: SlashCommandUse?
        for _ in 0..<3 { recent = SlashCommandUse.recorded(recent, at: now.addingTimeInterval(-Self.day)) }
        #expect(recent!.score(at: now) > old!.score(at: now))
    }

    @Test func nonFiniteOrNegativeScoresFailToDecode() {
        #expect(throws: DecodingError.self) { try decode(SlashCommandUse.self, #"{"at":"1970-01-01T00:00:00Z","score":-0.5}"#) }
        #expect(throws: DecodingError.self) { try decode(SlashCommandUse.self, #"{"at":"1970-01-01T00:00:00Z"}"#) }
    }
}
