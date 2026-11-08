import Testing

@testable import PercolatorUI

@Suite("VoicePicker", .timeLimit(.minutes(1)))
struct VoicePickerTests {
    private func voice(
        _ identifier: String, _ language: String = "en-US", quality: VoiceCandidate.Quality = .default,
        excluded: Bool = false
    ) -> VoiceCandidate {
        VoiceCandidate(identifier: identifier, language: language, quality: quality, isExcluded: excluded)
    }

    private func best(
        _ voices: [VoiceCandidate], language: String = "en", systemDefault: String? = nil,
        region: String? = nil
    ) -> String? {
        VoicePicker.best(among: voices, language: language, systemDefault: systemDefault, preferredRegion: region)?
            .identifier
    }

    @Test func premiumBeatsEnhancedBeatsDefault() {
        let voices = [voice("a", quality: .default), voice("b", quality: .enhanced), voice("c", quality: .premium)]
        #expect(best(voices) == "c")
        #expect(best(Array(voices.dropLast())) == "b")
    }

    @Test func onlyDefaultQualityGivesNil() {
        #expect(best([voice("a"), voice("b")]) == nil)
    }

    @Test func noMatchingLanguageGivesNil() {
        #expect(best([voice("a", "de-DE", quality: .premium)]) == nil)
        #expect(best([]) == nil)
    }

    @Test func languageMatchesBySubtag() {
        let voices = [voice("us", "en-US", quality: .enhanced), voice("gb", "en-GB", quality: .premium), voice("es", "es-ES", quality: .premium)]
        #expect(best(voices, language: "en") == "gb")
        #expect(best(voices, language: "es") == "es")
        #expect(best(voices, language: "e") == nil)
        #expect(best([voice("eng", "eng", quality: .premium)], language: "en") == nil)
        #expect(best([voice("under", "en_US", quality: .premium)], language: "en") == "under")
        #expect(best(voices, language: "EN") == "gb")
    }

    @Test func excludedVoicesAreSkippedEvenWhenPremium() {
        let voices = [voice("novelty", quality: .premium, excluded: true), voice("plain", quality: .enhanced)]
        #expect(best(voices) == "plain")
        #expect(best([voice("novelty", quality: .premium, excluded: true)]) == nil)
    }

    @Test func tieGoesToTheSystemDefault() {
        let voices = [voice("a", quality: .enhanced), voice("b", quality: .enhanced), voice("c", quality: .enhanced)]
        #expect(best(voices, systemDefault: "b", region: "en-US") == "b")
    }

    @Test func systemDefaultDoesNotBeatBetterQuality() {
        let voices = [voice("a", quality: .enhanced), voice("b", quality: .premium)]
        #expect(best(voices, systemDefault: "a") == "b")
    }

    @Test func tieWithoutSystemDefaultGoesToTheRegion() {
        let voices = [voice("gb", "en-GB", quality: .enhanced), voice("us", "en-US", quality: .enhanced)]
        #expect(best(voices, region: "en-US") == "us")
        #expect(best(voices, systemDefault: "nothing", region: "en-GB") == "gb")
    }

    @Test func finalTieGoesToIdentifierOrder() {
        let voices = [voice("b", quality: .enhanced), voice("a", quality: .enhanced)]
        #expect(best(voices) == "a")
        #expect(best(voices.reversed()) == "a")
    }

    @Test func detectsEnglish() {
        #expect(VoicePicker.language(of: "The quick brown fox jumps over the lazy dog near the river.", fallback: "fr") == "en")
    }

    @Test func detectsPortuguese() {
        let text = "O rápido cão castanho salta sobre a raposa preguiçosa perto do rio."
        #expect(VoicePicker.language(of: text, fallback: "en") == "pt")
    }

    @Test func detectsGerman() {
        let text = "Der schnelle braune Fuchs springt über den faulen Hund am Fluss."
        #expect(VoicePicker.language(of: text, fallback: "en") == "de")
    }

    @Test func fallsBackWhenUndetermined() {
        #expect(VoicePicker.language(of: "", fallback: "fr") == "fr")
        #expect(VoicePicker.language(of: "   ", fallback: "fr") == "fr")
        #expect(VoicePicker.language(of: "{ } ( ) ; = 1 2 3", fallback: "fr") == "fr")
    }
}
