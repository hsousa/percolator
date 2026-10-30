import AVFoundation
import Foundation
import NaturalLanguage

/// Which utterance is current, by identity, so a finish or cancel delivered late for a replaced one is ignored and the
/// current one ends at most once. Every begun utterance is kept until its end is handled: a freed one's identity could
/// otherwise be reused by the next, and its late cancel would end that one.
struct CurrentUtterance {
    private var current: ObjectIdentifier?
    private var unended: [ObjectIdentifier: AnyObject] = [:]

    mutating func begin(_ utterance: AnyObject) {
        let id = ObjectIdentifier(utterance)
        unended[id] = utterance
        current = id
    }

    /// True when `id` is the current utterance (now ended); false for any other, or one already ended.
    mutating func end(_ id: ObjectIdentifier) -> Bool {
        unended[id] = nil
        guard current == id else { return false }
        current = nil
        return true
    }

    var unendedCount: Int { unended.count }
}

/// Speaks with the best installed voice for the text's language (`VoicePicker`: highest quality, not novelty or
/// Personal Voice, ties to the system's default voice for the language, then the locale's region). When nothing better
/// than a default-quality voice is installed it sets no voice and uses the person's Spoken Content voice and rate
/// (`prefersAssistiveTechnologySettings`).
@MainActor public final class SystemSpeechSynthesizer: SpeechSynthesizing {
    public var onFinish: (@MainActor () -> Void)?

    private let synthesizer = AVSpeechSynthesizer()
    private let delegate = EndDelegate()
    private var utterance = CurrentUtterance()

    public init() {
        synthesizer.delegate = delegate
        delegate.onEnd = { [weak self] id in
            guard let self, utterance.end(id) else { return }
            onFinish?()
        }
    }

    public func speak(_ text: String) {
        synthesizer.stopSpeaking(at: .immediate)
        let next = AVSpeechUtterance(string: text)
        if let voice = Self.bestVoice(for: text) {
            next.voice = voice
            next.prefersAssistiveTechnologySettings = false
            next.rate = AVSpeechUtteranceDefaultSpeechRate
        } else {
            next.prefersAssistiveTechnologySettings = true
        }
        utterance.begin(next)
        synthesizer.speak(next)
    }

    public func stop() { synthesizer.stopSpeaking(at: .immediate) }

    private static func bestVoice(for text: String) -> AVSpeechSynthesisVoice? {
        let locale = Locale.current
        let language = VoicePicker.language(of: text, fallback: locale.language.languageCode?.identifier ?? "en")
        let installed = AVSpeechSynthesisVoice.speechVoices()
        let candidates = installed.map { voice in
            VoiceCandidate(
                identifier: voice.identifier, language: voice.language, quality: .init(voice.quality),
                isExcluded: voice.voiceTraits.contains(.isNoveltyVoice) || voice.voiceTraits.contains(.isPersonalVoice))
        }
        // The locale's region only means something for the locale's own language (no `pt-US`).
        let region = locale.language.languageCode?.identifier == language
            ? locale.language.region.map { "\(language)-\($0.identifier)" } : nil
        guard
            let best = VoicePicker.best(
                among: candidates, language: language,
                systemDefault: AVSpeechSynthesisVoice(language: language)?.identifier, preferredRegion: region)
        else { return nil }
        return installed.first { $0.identifier == best.identifier }
    }
}

private extension VoiceCandidate.Quality {
    init(_ quality: AVSpeechSynthesisVoiceQuality) {
        switch quality {
        case .premium: self = .premium
        case .enhanced: self = .enhanced
        default: self = .default
        }
    }
}

/// AVFoundation calls its delegate on arbitrary threads: each callback hops to the main actor with the utterance's
/// identity only (the utterance itself isn't `Sendable`).
@MainActor private final class EndDelegate: NSObject, AVSpeechSynthesizerDelegate {
    var onEnd: (@MainActor (ObjectIdentifier) -> Void)?

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in onEnd?(id) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in onEnd?(id) }
    }
}

/// Makes no sound: for UI tests and previews. "Speaking" lasts until `stop()`, or `finishAfter` when given.
@MainActor public final class SilentSpeechSynthesizer: SpeechSynthesizing {
    public var onFinish: (@MainActor () -> Void)?

    private let finishAfter: Duration?
    private let sleep: @MainActor (Duration) async -> Void
    private var speaking = false
    private var timer: Task<Void, Never>?

    public convenience init(finishAfter: Duration? = nil) {
        self.init(finishAfter: finishAfter, sleep: { try? await Task.sleep(for: $0) })
    }

    /// `sleep` is the timer's clock, so tests can release it by hand instead of waiting.
    init(finishAfter: Duration?, sleep: @escaping @MainActor (Duration) async -> Void) {
        self.finishAfter = finishAfter
        self.sleep = sleep
    }

    public func speak(_ text: String) {
        timer?.cancel()
        speaking = true
        guard let finishAfter else { return }
        timer = Task { [weak self, sleep] in
            await sleep(finishAfter)
            guard !Task.isCancelled else { return }
            self?.finish()
        }
    }

    public func stop() { finish() }

    private func finish() {
        timer?.cancel()
        timer = nil
        guard speaking else { return }
        speaking = false
        onFinish?()
    }
}
