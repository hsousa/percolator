import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct BrowserSyncRewriteTests {
    private let rewrite = RemoteLoopbackRewrite(forwards: [3000: 55000])
    private let tab = BrowserTab(id: BrowserTabID(host: HostID(rawValue: "h"), local: "b"), url: "http://localhost:3000/")

    /// The daemon's URL loads; WebKit commits the forwarded one; mapped back it is the daemon's page: nothing is reported.
    @Test func loadingTheDaemonURLCommitsForwardedAndReportsNothing() {
        var sync = BrowserSync()
        let loads = sync.receive(tab.url)
        #expect(loads)
        let committed = rewrite.original("http://localhost:55000/")
        let update = sync.committed(committed, daemon: tab)
        #expect(update == nil)
    }

    /// A redirect to another path on the forward: reported under the original spelling, never `localhost:55000`.
    @Test func aRedirectIsReportedWithTheOriginalURL() {
        var sync = BrowserSync()
        _ = sync.receive(tab.url)
        let update = sync.committed(rewrite.original("http://localhost:55000/login?next=%2F"), daemon: tab)
        #expect(update?.url == "http://localhost:3000/login?next=%2F")
        #expect(update?.url.contains("55000") == false)
    }

    /// A title is reported for the original URL, so the daemon keeps it (and a title for another URL text is dropped).
    @Test func titlesAreReportedAgainstTheOriginalURL() {
        var sync = BrowserSync()
        _ = sync.receive(tab.url)
        _ = sync.committed(rewrite.original("http://localhost:55000/"), daemon: tab)
        let update = sync.titleChanged("Dev", url: rewrite.original("http://localhost:55000/"), daemon: tab)
        #expect(update == BrowserUpdateParams(tabID: tab.id, url: "http://localhost:3000/", title: "Dev"))
    }

    /// Edge: a failed load of a forwarded URL is reported as the original.
    @Test func aFailedForwardedLoadIsReportedAsTheOriginal() {
        var sync = BrowserSync()
        _ = sync.receive(tab.url)
        let update = sync.failed(rewrite.original("http://localhost:55000/missing"), daemon: tab)
        #expect(update?.url == "http://localhost:3000/missing")
    }
}

/// #278: a same-port forward reports URLs as WebKit has them.
@Suite(.timeLimit(.minutes(1))) struct BrowserSyncSamePortTests {
    private let rewrite = RemoteLoopbackRewrite(forwards: [3000: 3000, 4000: 3000])
    private let tab = BrowserTab(id: BrowserTabID(host: HostID(rawValue: "h"), local: "b"), url: "http://localhost:3000/")

    @Test func aSamePortCommitReportsNothingAndARedirectKeepsItsURL() {
        var sync = BrowserSync()
        _ = sync.receive(tab.url)
        #expect(sync.committed(rewrite.original("http://localhost:3000/"), daemon: tab) == nil)
        let update = sync.committed(rewrite.original("http://localhost:3000/login?next=%2F"), daemon: tab)
        #expect(update?.url == "http://localhost:3000/login?next=%2F")
    }
}
