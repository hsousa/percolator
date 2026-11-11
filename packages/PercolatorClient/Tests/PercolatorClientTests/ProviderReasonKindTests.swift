import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// The reason kind's wording (#457): the banner, loss alert, pickers and Agents pane say why a provider can't run.
@Suite(.timeLimit(.minutes(1))) struct ProviderReasonKindTests {
    private static func info(_ kind: ProviderUnavailableKind?, reason: String? = "host text", path: [String]? = nil) -> ProviderInfo {
        ProviderInfo(id: .claude, displayName: "Claude", available: false, unavailableReason: reason, unavailableKind: kind, searchedPath: path)
    }

    @Test func eachKindHasItsSentence() {
        #expect(ProviderAvailability.explanation(listed: Self.info(.notFound, path: ["/usr/bin"])) == "Claude wasn't found on PATH.")
        // No searched path: a configured binary path didn't resolve.
        #expect(ProviderAvailability.explanation(listed: Self.info(.notFound)) == "Claude wasn't found at its configured binary path.")
        #expect(ProviderAvailability.explanation(listed: Self.info(.captureFailed)) == "Your login shell couldn't be read, so its PATH isn't known.")
        #expect(ProviderAvailability.explanation(listed: Self.info(.captureTimedOut)) == "Your login shell took too long to start, so its PATH isn't known.")
        #expect(ProviderAvailability.explanation(listed: Self.info(.incompatible)) == "host text")
    }

    @Test func noKindKeepsTheHostsReasonOrNone() {
        #expect(ProviderAvailability.explanation(listed: Self.info(nil)) == "host text")
        #expect(ProviderAvailability.explanation(listed: Self.info(nil, reason: "  ")) == nil)
        #expect(ProviderAvailability.explanation(listed: Self.info(.incompatible, reason: nil)) == nil)
    }

    @Test func theBlockCarriesTheKind() {
        let block = ProviderAvailability.composerBlock(provider: .claude, providers: [Self.info(.captureTimedOut)])
        #expect(block?.kind == .captureTimedOut)
        #expect(block?.reason == "Your login shell took too long to start, so its PATH isn't known.")
        let unlisted = ProviderAvailability.composerBlock(provider: .codex, providers: [Self.info(nil)])
        #expect(unlisted?.kind == nil)
    }

    @Test func searchedPathShowsSixThenACount() {
        let eight = (1...8).map { "/p\($0)" }
        #expect(ProviderAvailability.searchedPathSummary(Self.info(.notFound, path: eight)) == "/p1, /p2, /p3, /p4, /p5, /p6 and 2 more")
        #expect(ProviderAvailability.searchedPathSummary(Self.info(.notFound, path: ["~/bin", "/usr/bin"])) == "~/bin, /usr/bin")
        #expect(ProviderAvailability.searchedPathSummary(Self.info(.notFound, path: [])) == nil)
        #expect(ProviderAvailability.searchedPathSummary(Self.info(.notFound)) == nil)
        // Only a notFound kind searched anything worth showing.
        #expect(ProviderAvailability.searchedPathSummary(Self.info(.captureFailed, path: ["/a"])) == nil)
    }
}
