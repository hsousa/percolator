import Foundation
import NaturalLanguage

/// A speech voice reduced to what the choice needs, so the rule is testable without a synthesizer.
struct VoiceCandidate: Equatable {
    /// Ordered worst to best, so `<` compares quality.
    enum Quality: Int, Comparable {
        case `default`, enhanced, premium

        static func < (lhs: Quality, rhs: Quality) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    var identifier: String
    /// BCP-47, e.g. `en-US`.
    var language: String
    var quality: Quality
    /// Novelty and Personal Voice voices are never picked.
    var isExcluded: Bool
}

/// Chooses the best installed voice for a language: the highest quality, then the system's default voice for the
/// language, then the preferred region, then the identifier (so the choice is deterministic).
enum VoicePicker {
    /// The best voice for `language` (a language subtag such as `en`), or nil when nothing matches or the best is only
    /// default quality (the caller then keeps the person's Spoken Content voice).
    static func best(
        among voices: [VoiceCandidate], language: String, systemDefault: String?, preferredRegion: String?
    ) -> VoiceCandidate? {
        let wanted = subtag(of: language)
        let candidates = voices.filter { !$0.isExcluded && subtag(of: $0.language) == wanted }
        let region = preferredRegion?.lowercased()
        let best = candidates.min { lhs, rhs in
            if lhs.quality != rhs.quality { return lhs.quality > rhs.quality }
            let lhsDefault = lhs.identifier == systemDefault
            if lhsDefault != (rhs.identifier == systemDefault) { return lhsDefault }
            let lhsRegion = lhs.language.lowercased().replacingOccurrences(of: "_", with: "-") == region
            let rhsRegion = rhs.language.lowercased().replacingOccurrences(of: "_", with: "-") == region
            if lhsRegion != rhsRegion { return lhsRegion }
            return lhs.identifier < rhs.identifier
        }
        guard let best, best.quality > .default else { return nil }
        return best
    }

    /// The dominant language subtag of `text`, or `fallback` when it can't be told (empty, symbols, code).
    static func language(of text: String, fallback: String) -> String {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let top = recognizer.languageHypotheses(withMaximum: 1).first, top.value >= minimumConfidence
        else { return fallback }
        return subtag(of: top.key.rawValue)
    }

    private static let minimumConfidence = 0.5

    private static func subtag(of language: String) -> String {
        let end = language.firstIndex { $0 == "-" || $0 == "_" } ?? language.endIndex
        return language[..<end].lowercased()
    }
}
