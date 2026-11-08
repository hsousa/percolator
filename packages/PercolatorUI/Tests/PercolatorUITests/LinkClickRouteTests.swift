import Foundation
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct LinkClickRouteTests {
    static func route(_ string: String, commandDown: Bool = false, hasPreviewer: Bool = true) -> LinkClickRoute {
        LinkClickRoute.route(URL(string: string)!, commandDown: commandDown, hasPreviewer: hasPreviewer)
    }

    @Test func plainClickOnAWebLinkOpensWithoutCommand() {
        #expect(Self.route("https://github.com/acme/widgets/issues/42") == .open(URL(string: "https://github.com/acme/widgets/issues/42")!, commandDown: false))
        #expect(Self.route("http://example.com/a") == .open(URL(string: "http://example.com/a")!, commandDown: false))
        #expect(Self.route("HTTPS://example.com/a") == .open(URL(string: "HTTPS://example.com/a")!, commandDown: false))
    }

    @Test func commandClickOpensWithCommand() {
        #expect(Self.route("https://example.com/a", commandDown: true) == .open(URL(string: "https://example.com/a")!, commandDown: true))
        #expect(Self.route("http://example.com/a", commandDown: true) == .open(URL(string: "http://example.com/a")!, commandDown: true))
    }

    @Test(arguments: ["mailto:a@example.com", "file:///tmp/a.txt", "percolator://session?id=h:1", "percolator-dev://session?id=h:1"])
    func otherSchemesPassThrough(url: String) {
        #expect(Self.route(url) == .passThrough)
        #expect(Self.route(url, commandDown: true) == .passThrough)
    }

    @Test func withoutAPreviewerEverythingPassesThrough() {
        #expect(Self.route("https://example.com/a", hasPreviewer: false) == .passThrough)
        #expect(Self.route("https://example.com/a", commandDown: true, hasPreviewer: false) == .passThrough)
    }
}
