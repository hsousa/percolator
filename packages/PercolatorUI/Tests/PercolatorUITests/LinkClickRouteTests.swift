import Foundation
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct LinkClickRouteTests {
    static func route(_ string: String, commandDown: Bool = false, hasPreviewer: Bool = true, opensFiles: Bool = true) -> LinkClickRoute {
        LinkClickRoute.route(URL(string: string)!, commandDown: commandDown, hasPreviewer: hasPreviewer, opensFiles: opensFiles)
    }

    /// #477: a path (relative, absolute, `file://`, the rewrite's `percolator-file:`) opens the file's preview tab, with or
    /// without ⌘ and without a previewer.
    @Test(arguments: [
        ("docs/spec.md", "docs/spec.md"), ("/tmp/cv.pdf", "/tmp/cv.pdf"), ("file:///tmp/a.txt", "/tmp/a.txt"),
        ("percolator-file:docs/a%20b.md", "docs/a b.md"), ("spec.md:12", "spec.md")
    ])
    func filesOpenTheirPreview(url: String, path: String) {
        #expect(Self.route(url) == .openFile(path))
        #expect(Self.route(url, commandDown: true) == .openFile(path))
        #expect(Self.route(url, hasPreviewer: false) == .openFile(path))
    }

    /// #521: a host that can't open files never hands a path to the system; a `file:` URL goes to the default-app gate.
    @Test func withoutFilesPathsDoNothingAndFileURLsGoToTheGate() {
        #expect(Self.route("docs/spec.md", opensFiles: false) == .ignore)
        #expect(Self.route("/tmp/cv.pdf", opensFiles: false) == .ignore)
        #expect(Self.route("percolator-file:docs/a.md", opensFiles: false) == .ignore)
        #expect(Self.route("file:///tmp/a.txt", opensFiles: false) == .localFile(URL(string: "file:///tmp/a.txt")!))
    }

    /// #521: refused paths, fragments and a refused `percolator-file:` never reach the system's open.
    @Test func refusedPathsAndFragmentsDoNothing() {
        #expect(Self.route("../secret.md") == .ignore)
        #expect(Self.route("#section") == .ignore)
        #expect(Self.route("percolator-file:../secret.md") == .ignore)
    }

    /// #521: a `file:` URL the transcript rules refuse (`..`, an app, a script) goes to the default-app gate, never straight
    /// to the system (`run.command` would run in Terminal).
    @Test(arguments: ["file:///tmp/../Users/me/run.command", "file:///Users/me/x/../Tool.app", "FILE:///tmp/x/../a.sh"])
    func refusedFileURLsGoToTheGate(url: String) {
        #expect(Self.route(url) == .localFile(URL(string: url)!))
        #expect(Self.route(url, commandDown: true, hasPreviewer: false) == .localFile(URL(string: url)!))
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

    @Test(arguments: ["mailto:a@example.com", "MAILTO:a@example.com"])
    func mailOpensWithoutAsking(url: String) {
        #expect(Self.route(url) == .passThrough)
        #expect(Self.route(url, commandDown: true, hasPreviewer: false, opensFiles: false) == .passThrough)
    }

    /// #521: every other scheme asks first (Terminal, Finder mounts, Add Host, whatever app claims it).
    @Test(arguments: [
        "ssh://root@example.com", "smb://nas/share", "vnc://10.0.0.2", "percolator://pair?code=1", "percolator-dev://session?id=h:1",
        "x-unknown-thing:do", "tel:123", "javascript:alert(1)"
    ])
    func otherSchemesAsk(url: String) {
        #expect(Self.route(url) == .ask(URL(string: url)!))
        #expect(Self.route(url, commandDown: true, hasPreviewer: false, opensFiles: false) == .ask(URL(string: url)!))
    }

    @Test func withoutAPreviewerWebLinksPassThrough() {
        #expect(Self.route("https://example.com/a", hasPreviewer: false) == .passThrough)
        #expect(Self.route("https://example.com/a", commandDown: true, hasPreviewer: false) == .passThrough)
    }
}
