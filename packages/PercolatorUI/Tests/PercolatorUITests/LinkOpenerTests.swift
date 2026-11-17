import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #739: one click path for every transcript link (SwiftUI link runs and drawn rows): `LinkOpener` follows
/// `LinkClickRoute` (ADR 0007): web through the previewer with the ⌘ state, files through `TranscriptFiles`, `mailto:`
/// to the system, any other scheme only once asked, fragments nowhere.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct LinkOpenerTests {
    @MainActor final class Log {
        var inherited: [URL] = []
        var opened: [(URL, Bool)] = []
        var files: [String] = []
        var asked: [URL] = []
        var local: [URL] = []
    }

    static func opener(_ log: Log, previewer hasPreviewer: Bool = true, files hasFiles: Bool = true, accepts: Bool = false) -> LinkOpener {
        let files = TranscriptFiles(
            session: SessionID(host: HostID(rawValue: "h"), local: "s"), thumbnails: TranscriptThumbnails(),
            open: { log.files.append($0) }, read: { _ in Data() }, openLocal: { log.local.append($0) })
        let previewer = LinkPreviewer(hostName: nil, lookup: { _ in .unavailable }, cached: { _ in nil },
                                      open: { log.opened.append(($0, $1)) })
        return LinkOpener(
            previewer: hasPreviewer ? previewer : nil, files: hasFiles ? files : nil,
            inherited: { log.inherited.append($0) }, confirm: { log.asked.append($0); return accepts })
    }

    @Test func webLinksOpenThroughThePreviewerWithTheCommandState() {
        let log = Log()
        let url = URL(string: "https://example.com/a")!
        #expect(Self.opener(log).open(url, commandDown: false) == .open(url, commandDown: false))
        #expect(Self.opener(log).open(url, commandDown: true) == .open(url, commandDown: true))
        #expect(log.opened.map(\.0) == [url, url])
        #expect(log.opened.map(\.1) == [false, true])
        #expect(log.inherited.isEmpty)
    }

    @Test func withoutAPreviewerWebLinksGoToTheSystem() {
        let log = Log()
        let url = URL(string: "https://example.com/a")!
        Self.opener(log, previewer: false).open(url, commandDown: false)
        #expect(log.inherited == [url])
        #expect(log.opened.isEmpty)
    }

    @Test func fileLinksOpenTheirPreviewTab() {
        let log = Log()
        let url = TranscriptFileLinks.url(forPath: "Sources/App.swift")!
        #expect(Self.opener(log).open(url, commandDown: false) == .openFile("Sources/App.swift"))
        #expect(log.files == ["Sources/App.swift"])
        #expect(log.inherited.isEmpty)
    }

    @Test func aLocalFileURLGoesToTheDefaultAppGate() {
        let log = Log()
        let url = URL(fileURLWithPath: "/tmp/notes.txt")
        Self.opener(log, files: false).open(url, commandDown: false)
        #expect(log.local.isEmpty, "no files: nothing")
        #expect(log.inherited.isEmpty)
        let withFiles = Log()
        _ = Self.opener(withFiles).open(URL(string: "file:///etc/hosts")!, commandDown: false)
        #expect(withFiles.inherited.isEmpty)
    }

    @Test func mailtoGoesToTheSystem() {
        let log = Log()
        let url = URL(string: "mailto:a@example.com")!
        Self.opener(log).open(url, commandDown: false)
        #expect(log.inherited == [url])
        #expect(log.asked.isEmpty)
    }

    @Test func otherSchemesOpenOnlyOnceAsked() async {
        let refused = Log()
        let url = URL(string: "vscode://open?file=x")!
        #expect(Self.opener(refused).open(url, commandDown: false) == .ask(url))
        _ = await waitUntil { !refused.asked.isEmpty }
        await Task.yield()
        #expect(refused.inherited.isEmpty)

        let accepted = Log()
        Self.opener(accepted, accepts: true).open(url, commandDown: false)
        _ = await waitUntil { accepted.inherited == [url] }
        #expect(accepted.asked == [url])
    }

    @Test func fragmentsGoNowhere() {
        let log = Log()
        #expect(Self.opener(log).open(URL(string: "#section")!, commandDown: false) == .ignore)
        #expect(log.inherited.isEmpty && log.opened.isEmpty && log.files.isEmpty && log.asked.isEmpty)
    }

    @Test func eachRouteSaysWhetherItDismissesACard() {
        let url = URL(string: "https://example.com")!
        #expect(LinkClickRoute.open(url, commandDown: false).dismissesCard)
        #expect(LinkClickRoute.openFile("a").dismissesCard)
        #expect(LinkClickRoute.ask(url).dismissesCard)
        #expect(LinkClickRoute.localFile(url).dismissesCard)
        #expect(!LinkClickRoute.passThrough.dismissesCard)
        #expect(!LinkClickRoute.ignore.dismissesCard)
    }
}
