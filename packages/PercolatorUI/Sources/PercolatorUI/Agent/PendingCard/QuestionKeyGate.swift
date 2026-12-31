import Foundation
import Observation
import PercolatorClient

/// When a question card's keys may answer (#848): a digit or bare ↩ acts only once `quiet` has passed since all of the
/// card appearing (`restart()` on appear), the card taking the keys (`tookKeys()`) and the last key the card saw
/// (`keyDown`). Typing "add 2 tests" as the card pops up answers nothing. Clicks are never gated. One gate per card
/// (the card is keyed by its draft's id, so a new prompt with the same options starts over). A question that takes the
/// shown one's place by itself starts over too (#1703: `questionChanged`).
///
/// The Mac feeds every key down in the card's window (`QuestionKeyMonitor`): ignored keys, Tab, Esc, repeats, keypad
/// Enter; the card's own digit/↩ then asks for that key's verdict (`mayAct`). Unmonitored (iOS), the card sees only its
/// own presses: each one is the key.
@MainActor @Observable
final class QuestionKeyGate {
    static let quiet: Duration = .seconds(1)

    /// The quiet has passed: the next key may act.
    private(set) var isQuiet = false
    /// A key monitor feeds every key (`keyDown`); otherwise each `mayAct` is itself the key.
    @ObservationIgnored var isMonitored = false

    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private var timer: Task<Void, Never>?
    /// The monitored key's verdict, taken once by `mayAct`.
    @ObservationIgnored private var verdict = false

    init(clock: any Clock<Duration> = ContinuousClock()) {
        self.clock = clock
    }

    isolated deinit { timer?.cancel() }

    /// The quiet starts over (the card appeared, took the keys, or saw a key).
    func restart() {
        isQuiet = false
        timer?.cancel()
        let clock = clock
        timer = Task { [weak self] in
            try? await clock.sleep(for: Self.quiet)
            guard !Task.isCancelled else { return }
            self?.isQuiet = true
        }
    }

    func tookKeys() { restart() }

    @ObservationIgnored private var paged: QuestionDraft.Key?

    /// The person is moving to this question themselves: no quiet for it.
    func personPaged(to question: QuestionDraft.Key?) { paged = question }

    /// Another question shows. Unless the person paged to it (the shown one's request went), the quiet starts over: the
    /// key they were about to press was for the one that left. Returns whether it came by itself.
    func questionChanged(to question: QuestionDraft.Key?) -> Bool {
        defer { paged = nil }
        if question == paged { return false }
        restart()
        return true
    }

    /// A key down the card saw (monitored). `otherFieldEditing`: another live text field has the keyboard, so the key is
    /// that field's text. Returns whether the key must be swallowed: Tab/⇧Tab and Esc before the quiet only count (Tab
    /// would move into a field, Esc switch to the terminal and hand it the next key).
    @discardableResult
    func keyDown(characters: String?, isRepeat: Bool, otherFieldEditing: Bool) -> Bool {
        verdict = isQuiet && !isRepeat && !otherFieldEditing
        let swallow = !isQuiet && Self.isNavigation(characters)
        restart()
        return swallow
    }

    /// Tab, back-tab (U+0019) or Esc.
    nonisolated static func isNavigation(_ characters: String?) -> Bool {
        characters == "\t" || characters == "\u{19}" || characters == "\u{1B}"
    }

    /// A digit or bare ↩ shortcut fired: whether it may answer. Monitored: the verdict on the key that fired it, once (a
    /// second action on the same key never acts). Unmonitored: this press is the key.
    func mayAct() -> Bool {
        if isMonitored {
            defer { verdict = false }
            return verdict
        }
        let acts = isQuiet
        restart()
        return acts
    }

    /// ↩ in one of the card's fields (notes, Other): withheld only while nothing was typed in it since it took the
    /// keyboard and the card isn't quiet. Typed text is never withheld.
    func fieldReturnActs(typedSinceFocus: Bool) -> Bool {
        let acts = mayAct()
        return typedSinceFocus || acts
    }
}
