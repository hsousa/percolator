import Foundation
#if os(macOS)
import AppKit
#endif
@testable import PercolatorClient
import Testing
@testable import PercolatorUI

/// #848: a digit or bare ↩ answers a question card only after a quiet second since the card appeared, took the keys
/// and saw its last key.
@MainActor @Suite(.timeLimit(.minutes(1))) struct QuestionKeyGateTests {
    private let clock = ManualClock()

    private func appeared(monitored: Bool = false) -> QuestionKeyGate {
        let gate = QuestionKeyGate(clock: clock)
        gate.isMonitored = monitored
        gate.restart()
        return gate
    }

    /// Lets `duration` pass on the gate's timer (started by its last restart).
    private func pass(_ duration: Duration) async {
        await clock.waitForSleepers()
        clock.advance(by: duration)
    }

    private func quiet(_ gate: QuestionKeyGate) async {
        await pass(QuestionKeyGate.quiet)
        _ = await waitFor { gate.isQuiet }
    }

    @Test func aKeyInsideTheQuietDoesNothingAndOneAfterItActs() async {
        let gate = appeared()
        #expect(!gate.mayAct(), "the card just appeared")
        await pass(QuestionKeyGate.quiet - .milliseconds(1))
        #expect(!gate.isQuiet)
        await quiet(gate)
        #expect(gate.mayAct())
        #expect(!gate.mayAct(), "the press that acted starts the quiet over")
    }

    /// Unmonitored (iOS), a refused press is a key too: pressing every half second never answers.
    @Test func pressingWithinTheQuietKeepsRefusingUnmonitored() async {
        let gate = appeared()
        for _ in 0..<6 {
            await pass(.milliseconds(500))
            #expect(!gate.mayAct())
        }
    }

    /// Three seconds of typing (letters and digits, a key every 150 ms): no digit answers.
    @Test func continuousTypingWithDigitsAnswersNothing() async {
        let gate = appeared(monitored: true)
        await quiet(gate)
        // 21 keys 150 ms apart: three seconds.
        for (index, character) in "add 2 tests, 1 more 3".enumerated() {
            if index > 0 { await pass(.milliseconds(150)) }
            gate.keyDown(characters: String(character), isRepeat: false, otherFieldEditing: false)
            if character.isNumber { #expect(!gate.mayAct(), "\(character) at \(index)") }
        }
    }

    @Test func aMonitoredKeyAfterTheQuietActsOnce() async {
        let gate = appeared(monitored: true)
        await quiet(gate)
        gate.keyDown(characters: "2", isRepeat: false, otherFieldEditing: false)
        #expect(gate.mayAct())
        #expect(!gate.mayAct(), "a second action on the same key never acts")
    }

    /// Holding Delete then typing "2": every repeat is a key, so the digit lands inside the quiet.
    @Test func keyRepeatsCountAndNeverAct() async {
        let gate = appeared(monitored: true)
        await quiet(gate)
        gate.keyDown(characters: "\u{7F}", isRepeat: false, otherFieldEditing: false)
        for _ in 0..<5 {
            await pass(.milliseconds(80))
            gate.keyDown(characters: "\u{7F}", isRepeat: true, otherFieldEditing: false)
        }
        gate.keyDown(characters: "2", isRepeat: false, otherFieldEditing: false)
        #expect(!gate.mayAct())

        await quiet(gate)
        gate.keyDown(characters: "2", isRepeat: true, otherFieldEditing: false)
        #expect(!gate.mayAct(), "only the first press acts, never its repeats")
    }

    /// Keypad Enter (U+0003) and ignored keys still count.
    @Test func everyKeyCountsTowardTheLastKey() async {
        let gate = appeared(monitored: true)
        await quiet(gate)
        gate.keyDown(characters: "\u{3}", isRepeat: false, otherFieldEditing: false)
        await pass(.milliseconds(500))
        gate.keyDown(characters: "\r", isRepeat: false, otherFieldEditing: false)
        #expect(!gate.mayAct())
    }

    @Test func tabBackTabAndEscBeforeTheQuietAreSwallowedButCount() async {
        let gate = appeared(monitored: true)
        for key in ["\t", "\u{19}", "\u{1B}"] {
            #expect(gate.keyDown(characters: key, isRepeat: false, otherFieldEditing: false), "\(key.unicodeScalars.first!.value)")
            #expect(!gate.isQuiet)
        }
        #expect(!gate.keyDown(characters: "x", isRepeat: false, otherFieldEditing: false), "other keys pass through")
        await quiet(gate)
        #expect(!gate.keyDown(characters: "\t", isRepeat: false, otherFieldEditing: false), "after the quiet Tab moves on")
        #expect(!gate.isQuiet, "and still counts")
    }

    @Test func anotherFieldsTextNeverActs() async {
        let gate = appeared(monitored: true)
        await quiet(gate)
        gate.keyDown(characters: "2", isRepeat: false, otherFieldEditing: true)
        #expect(!gate.mayAct())
    }

    @Test func takingTheKeysStartsTheQuietOver() async {
        let gate = appeared()
        await quiet(gate)
        gate.tookKeys()
        #expect(!gate.isQuiet)
        #expect(!gate.mayAct())
    }

    /// #1703: a question taking the shown one's place by itself starts the quiet over; one the person paged to doesn't.
    @Test func aQuestionThatCameByItselfStartsTheQuietOver() async {
        let first = QuestionDraft.Key(requestID: "q1", index: 0), second = QuestionDraft.Key(requestID: "q2", index: 0)
        let gate = appeared()
        await quiet(gate)
        gate.personPaged(to: second)
        #expect(!gate.questionChanged(to: second))
        #expect(gate.isQuiet)
        #expect(gate.questionChanged(to: first))
        #expect(!gate.isQuiet)
    }

    /// A field's ↩ after Tab-in (nothing typed) waits for the quiet; after typing it always submits.
    @Test func fieldReturnWithheldOnlyUntypedInsideTheQuiet() async {
        let gate = appeared(monitored: true)
        gate.keyDown(characters: "\t", isRepeat: false, otherFieldEditing: false)
        gate.keyDown(characters: "\r", isRepeat: false, otherFieldEditing: false)
        #expect(!gate.fieldReturnActs(typedSinceFocus: false), "Tab-in then ↩ at once")

        gate.keyDown(characters: "a", isRepeat: false, otherFieldEditing: false)
        gate.keyDown(characters: "\r", isRepeat: false, otherFieldEditing: false)
        #expect(gate.fieldReturnActs(typedSinceFocus: true), "typed text is never withheld")

        await quiet(gate)
        gate.keyDown(characters: "\r", isRepeat: false, otherFieldEditing: false)
        #expect(gate.fieldReturnActs(typedSinceFocus: false), "untyped, after the quiet")
    }

    /// A new prompt is a new card (keyed by request id) and so a new gate: never quiet at first, whatever its options.
    @Test func aNewGateStartsUnquiet() {
        let gate = QuestionKeyGate(clock: clock)
        #expect(!gate.isQuiet)
        #expect(!gate.mayAct())
    }

    @Test func theQuietIsOneSecond() {
        #expect(QuestionKeyGate.quiet == .seconds(1))
    }

    #if os(macOS)
    /// A sidebar rename or the composer (an editable text view) has the keyboard: its text never answers; the card's own
    /// field, a read-only text view or no text view at all don't count.
    @Test func anotherEditableTextViewIsAnotherField() {
        let editable = NSTextView()
        let readOnly = NSTextView()
        readOnly.isEditable = false
        #expect(QuestionKeyMonitor.otherFieldEditing(firstResponder: editable, cardFieldFocused: false))
        #expect(!QuestionKeyMonitor.otherFieldEditing(firstResponder: editable, cardFieldFocused: true))
        #expect(!QuestionKeyMonitor.otherFieldEditing(firstResponder: readOnly, cardFieldFocused: false))
        #expect(!QuestionKeyMonitor.otherFieldEditing(firstResponder: NSView(), cardFieldFocused: false))
        #expect(!QuestionKeyMonitor.otherFieldEditing(firstResponder: nil, cardFieldFocused: false))
    }
    #endif
}
