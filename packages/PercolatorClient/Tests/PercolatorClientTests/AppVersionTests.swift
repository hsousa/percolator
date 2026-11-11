import Foundation
import PercolatorClient
import Testing

/// The app's own version as both apps show it (Mac version-mismatch banner, iOS Settings).
@Suite(.timeLimit(.minutes(1))) struct AppVersionTests {
    @Test func readsTheBundleKeys() {
        let version = AppVersion(info: ["CFBundleShortVersionString": "3.1", "CFBundleVersion": "77"])
        #expect(version == AppVersion(short: "3.1", build: "77"))
        #expect(version.display == "3.1 (77)")
    }

    @Test func aMissingOrNonStringKeyReadsAQuestionMark() {
        #expect(AppVersion(info: nil).display == "? (?)")
        #expect(AppVersion(info: ["CFBundleVersion": 5]).display == "? (?)")
        #expect(AppVersion(info: ["CFBundleShortVersionString": "2.0"]).display == "2.0 (?)")
    }

    @Test func mainReadsTheGivenBundle() {
        #expect(AppVersion.main(.main) == AppVersion(info: Bundle.main.infoDictionary))
    }
}
