import Foundation
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct LinkClickRouteTests {
    static func route(_ string: String, commandDown: Bool = false, hasPreviewer: Bool = true, opensFiles: Bool = true) -> LinkClickRoute {
        LinkClickRoute.route(URL(string: string)!, commandDown: commandDown, hasPreviewer: hasPreviewer, opensFiles: opensFiles)
    }

    /// #477: a path (relative, absolute, `file://`, the rewrite's `percolator-file:`) opens the file's preview tab, with or
    /// without ⌘ and without a previewer; a host that can't open files lets it pass through.
    @Test(arguments: [
        ("docs/spec.md", "docs/spec.md"), ("/tmp/cv.pdf", "/tmp/cv.pdf"), ("file:///tmp/a.txt", "/tmp/a.txt"),
        ("percolator-file:docs/a%20b.md", "docs/a b.md")
    ])
    func filesOpenTheirPreview(url: String, path: String) {
        #expect(Self.route(url) == .openFile(path))
        #expect(Self.route(url, commandDown: true) == .openFile(path))
        #expect(Self.route(url, hasPreviewer: false) == .openFile(path))
        #expect(Self.route(url, opensFiles: false) == .passThrough)
    }

    @Test func refusedPathsAndFragmentsPassThrough() {
        #expect(Self.route("../secret.md") == .passThrough)
        #expect(Self.route("#section") == .passThrough)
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

    @Test(arguments: ["mailto:a@example.com", "percolator://session?id=h:1", "percolator-dev://session?id=h:1"])
    func otherSchemesPassThrough(url: String) {
        #expect(Self.route(url) == .passThrough)
        #expect(Self.route(url, commandDown: true) == .passThrough)
    }

    @Test func withoutAPreviewerEverythingPassesThrough() {
        #expect(Self.route("https://example.com/a", hasPreviewer: false) == .passThrough)
        #expect(Self.route("https://example.com/a", commandDown: true, hasPreviewer: false) == .passThrough)
    }
}
