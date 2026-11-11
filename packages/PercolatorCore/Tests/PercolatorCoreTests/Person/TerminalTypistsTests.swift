import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Typing provenance (ADR 0005, #491): who other than the person last typed into a terminal, and when it is noted.
@Suite(.timeLimit(.minutes(1))) struct TerminalTypistsTests {
    static let host = HostID(rawValue: "t")
    static let terminal = TerminalID(host: host, local: "term")
    static let other = TerminalID(host: host, local: "other")
    static let agent = Typist.other("an agent")
    static let note = ", after typing from an agent"

    let clock = ManualClock()
    let typists: TerminalTypists

    init() {
        typists = TerminalTypists(clock: clock)
    }

    @Test func nothingTypedHasNoNote() {
        #expect(typists.provenance(for: Self.terminal) == nil)
        #expect(typists.count == 0)
    }

    @Test func theUnverifiedLocalLabel() {
        typists.typed(Self.terminal, by: .unverifiedLocal)
        #expect(typists.provenance(for: Self.terminal) == ", after typing from a program outside the Percolator app")
    }

    @Test func untouchedByThePersonTheNoteOutlivesTheWindow() {
        typists.typed(Self.terminal, by: Self.agent)
        #expect(typists.provenance(for: Self.terminal) == Self.note)
        clock.advance(by: .seconds(3600))
        #expect(typists.provenance(for: Self.terminal) == Self.note)
    }

    @Test func thePersonTypingWithinTheWindowKeepsTheNoteUntilItCloses() {
        typists.typed(Self.terminal, by: Self.agent)
        clock.advance(by: .seconds(5))
        // The person presses Enter on what the agent typed.
        typists.typed(Self.terminal, by: .person)
        clock.advance(by: .seconds(24) + .milliseconds(999))
        #expect(typists.provenance(for: Self.terminal) == Self.note)
        clock.advance(by: .milliseconds(1))
        #expect(typists.provenance(for: Self.terminal) == nil, "30 s after the input, with the person typing since")
    }

    @Test func thePersonTypingAfterTheWindowClearsTheRecord() {
        typists.typed(Self.terminal, by: Self.agent)
        clock.advance(by: .seconds(29) + .milliseconds(999))
        #expect(typists.provenance(for: Self.terminal) == Self.note)
        clock.advance(by: .milliseconds(1))
        #expect(typists.provenance(for: Self.terminal) == Self.note, "nobody typed since")
        typists.typed(Self.terminal, by: .person)
        #expect(typists.provenance(for: Self.terminal) == nil)
        #expect(typists.count == 0)
    }

    @Test func thePersonAloneLeavesNoRecord() {
        typists.typed(Self.terminal, by: .person)
        #expect(typists.count == 0)
        #expect(typists.provenance(for: Self.terminal) == nil)
    }

    @Test func newInputRestartsTheWindowAndNamesTheLatest() {
        typists.typed(Self.terminal, by: Self.agent)
        clock.advance(by: .seconds(10))
        typists.typed(Self.terminal, by: .person)
        clock.advance(by: .seconds(25))
        typists.typed(Self.terminal, by: .other("someone else"))
        clock.advance(by: .seconds(5))
        typists.typed(Self.terminal, by: .person)
        clock.advance(by: .seconds(20))
        #expect(typists.provenance(for: Self.terminal) == ", after typing from someone else")
    }

    @Test func recordsArePerTerminal() {
        typists.typed(Self.terminal, by: Self.agent)
        #expect(typists.provenance(for: Self.other) == nil)
        clock.advance(by: .seconds(31))
        typists.typed(Self.other, by: .person)
        #expect(typists.provenance(for: Self.terminal) == Self.note)
    }

    @Test func forgettingATerminalDropsItsRecord() {
        typists.typed(Self.terminal, by: Self.agent)
        typists.typed(Self.other, by: Self.agent)
        typists.forget(Self.terminal)
        #expect(typists.provenance(for: Self.terminal) == nil)
        #expect(typists.provenance(for: Self.other) == Self.note)
        #expect(typists.count == 1)
    }

    @Test func aNewTrackerStartsEmpty() {
        typists.typed(Self.terminal, by: Self.agent)
        // A daemon restart builds a new one: nothing is persisted.
        let restarted = TerminalTypists(clock: clock)
        #expect(restarted.provenance(for: Self.terminal) == nil)
        #expect(restarted.count == 0)
    }

    @Test func theNoteFitsTheWireLimit() {
        typists.typed(Self.terminal, by: .unverifiedLocal)
        let note = typists.provenance(for: Self.terminal) ?? String(repeating: "x", count: 1000)
        #expect(note.utf8.count <= PersonApprovalRequest.maxProvenanceBytes)
    }
}
