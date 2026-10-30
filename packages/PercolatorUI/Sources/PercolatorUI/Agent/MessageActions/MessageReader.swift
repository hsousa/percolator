import Foundation
import Observation

/// Speaks text. One utterance plays at a time; a host owns the implementation (the system voice, or a silent one for
/// UI tests, which must never make sound).
@MainActor public protocol SpeechSynthesizing: AnyObject {
    /// Called once when the current utterance ends (finished or stopped); never for a replaced one.
    var onFinish: (@MainActor () -> Void)? { get set }
    /// Replaces whatever is playing.
    func speak(_ text: String)
    func stop()
}

/// The app-wide read-aloud state: which transcript row is being spoken, if any. At most one row at a time, and one voice
/// app-wide: the row id is not scoped to a transcript, so the same reply shown in two transcripts shows Stop Reading in
/// both, and closing either transcript stops it.
@MainActor @Observable public final class MessageReader {
    public private(set) var speakingRowID: String?

    @ObservationIgnored private let synthesizer: any SpeechSynthesizing
    /// Bumped by every read and stop, so an end-of-utterance callback from a read that was replaced or stopped can't
    /// clear a newer row.
    @ObservationIgnored private var generation = 0

    public init(synthesizer: any SpeechSynthesizing) { self.synthesizer = synthesizer }

    /// Speaks `markdown`'s prose for `rowID`, replacing any other row. Does nothing (and leaves a playing row playing)
    /// when the message has no prose.
    public func read(rowID: String, markdown: String) {
        let prose = SpokenProse.text(fromMarkdown: markdown)
        guard !prose.isEmpty else { return }
        stop()
        generation += 1
        let mine = generation
        speakingRowID = rowID
        synthesizer.onFinish = { [weak self] in
            guard let self, generation == mine else { return }
            speakingRowID = nil
        }
        synthesizer.speak(prose)
    }

    /// Stops at once; the row stops showing as speaking without waiting for the synthesizer.
    public func stop() {
        guard speakingRowID != nil else { return }
        generation += 1
        speakingRowID = nil
        synthesizer.stop()
    }

    public func stopIfReading(any rowIDs: some Sequence<String>) {
        guard let speaking = speakingRowID, rowIDs.contains(speaking) else { return }
        stop()
    }

    /// The transcript rule: stop when `old` held the speaking row and `new` doesn't.
    public func rowsChanged(from old: [String], to new: [String]) {
        guard let speaking = speakingRowID, old.contains(speaking), !new.contains(speaking) else { return }
        stop()
    }
}
