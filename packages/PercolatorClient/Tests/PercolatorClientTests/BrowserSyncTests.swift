import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

@Suite struct BrowserSyncTests {
    static let id = BrowserTabID(host: HostID(rawValue: "h"), local: "b")
    static func tab(_ url: String, _ title: String? = nil) -> BrowserTab { BrowserTab(id: id, url: url, title: title) }

    @Test func aDaemonURLLoadsOnceAndATitleOnlyChangeLoadsNothing() {
        var sync = BrowserSync()
        #expect(sync.receive("http://localhost:1/") == true)
        #expect(sync.receive("http://localhost:1/") == false)
        #expect(sync.committed("http://localhost:1/", fromDaemon: true, daemon: Self.tab("http://localhost:1/")) == nil)
        #expect(sync.receive("http://localhost:1/") == false)
    }

    @Test func aTitleOnlyEventAfterThePersonNavigatedDoesNotReloadTheDaemonURL() {
        var sync = BrowserSync()
        #expect(sync.receive("http://localhost:1/") == true)
        _ = sync.committed("http://localhost:1/docs", fromDaemon: false, daemon: Self.tab("http://localhost:1/"))
        // Same daemon URL, only its title changed: the person's page stays.
        #expect(sync.receive("http://localhost:1/") == false)
    }

    @Test func aNewTabLoadsNothing() {
        var sync = BrowserSync()
        #expect(sync.receive("") == false)
    }

    @Test func aPersonsNavigationIsReportedAndItsEchoIsNotReloaded() {
        var sync = BrowserSync()
        _ = sync.receive("http://localhost:1/")
        let update = sync.committed("http://localhost:1/docs", fromDaemon: false, daemon: Self.tab("http://localhost:1/"))
        #expect(update == BrowserUpdateParams(tabID: Self.id, url: "http://localhost:1/docs"))
        #expect(sync.receive("http://localhost:1/docs") == false)
    }

    @Test func aLateEchoOfAnEarlierReportLoadsNothing() {
        var sync = BrowserSync()
        _ = sync.receive("http://localhost:1/a")
        let daemon = Self.tab("http://localhost:1/a")
        #expect(sync.committed("http://localhost:1/b", fromDaemon: false, daemon: daemon) != nil)
        #expect(sync.committed("http://localhost:1/c", fromDaemon: false, daemon: daemon) != nil)
        #expect(sync.receive("http://localhost:1/b") == false)
        #expect(sync.receive("http://localhost:1/c") == false)
        // Both echoes consumed: another client's later move back to b loads.
        #expect(sync.receive("http://localhost:1/b") == true)
    }

    @Test func anInstantClientSideRedirectIsNotUndoneByItsFirstEcho() {
        var sync = BrowserSync()
        let daemon = Self.tab("")
        // Typed /start; the page replaced itself with /home at once: two commits, two reports.
        #expect(sync.committed("http://localhost:1/start", fromDaemon: false, daemon: daemon) != nil)
        #expect(sync.committed("http://localhost:1/home", fromDaemon: false, daemon: daemon) != nil)
        #expect(sync.receive("http://localhost:1/start") == false)
        #expect(sync.receive("http://localhost:1/home") == false)
    }

    @Test func pendingEchoesAreBounded() {
        var sync = BrowserSync()
        let daemon = Self.tab("")
        for index in 0..<20 { _ = sync.committed("http://localhost:1/\(index)", fromDaemon: false, daemon: daemon) }
        #expect(sync.unechoed.count == BrowserSync.maxUnechoed)
        #expect(sync.unechoed.last == "http://localhost:1/19")
    }

    @Test func aForeignLoadBetweenAReportAndItsEchoStillFollowsTheDaemonsFinalState() {
        var sync = BrowserSync()
        _ = sync.receive("http://localhost:1/a")
        _ = sync.committed("http://localhost:1/b", fromDaemon: false, daemon: Self.tab("http://localhost:1/a"))
        // Another client's X reached the daemon first; B (the daemon's final state) comes after.
        #expect(sync.receive("http://localhost:1/x") == true)
        #expect(sync.receive("http://localhost:1/b") == true)
    }

    @Test func anotherClientsNavigationIsLoaded() {
        var sync = BrowserSync()
        _ = sync.receive("http://localhost:1/")
        #expect(sync.receive("http://localhost:1/other") == true)
    }

    @Test func aRedirectOfADaemonLoadIsNeverReportedNorReloaded() {
        var sync = BrowserSync()
        let daemon = Self.tab("http://localhost:1/")
        #expect(sync.receive(daemon.url) == true)
        #expect(sync.committed("http://localhost:1/login", fromDaemon: true, daemon: daemon) == nil)
        #expect(sync.titleChanged("Log In", url: "http://localhost:1/login", daemon: daemon) == nil)
        // The daemon's URL is unchanged: the redirect doesn't make it a new one to load.
        #expect(sync.receive(daemon.url) == false)
    }

    @Test func aReloadOfTheDaemonURLReportsNothing() {
        var sync = BrowserSync()
        _ = sync.receive("http://localhost:1/")
        #expect(sync.committed("http://localhost:1/", fromDaemon: false, daemon: Self.tab("http://localhost:1/")) == nil)
    }

    @Test func aFailedLoadThePersonTypedIsReported() {
        var sync = BrowserSync()
        let update = sync.failed("http://localhost:5174/", fromDaemon: false, daemon: Self.tab(""))
        #expect(update == BrowserUpdateParams(tabID: Self.id, url: "http://localhost:5174/"))
        #expect(sync.failed("http://localhost:5174/", fromDaemon: true, daemon: Self.tab("http://localhost:5174/")) == nil)
    }

    @Test func aTitleIsReportedForTheDaemonsURLOrTheOneThisClientReported() {
        var sync = BrowserSync()
        _ = sync.receive("http://localhost:1/")
        #expect(sync.titleChanged("Home", url: "http://localhost:1/", daemon: Self.tab("http://localhost:1/"))
            == BrowserUpdateParams(tabID: Self.id, url: "http://localhost:1/", title: "Home"))
        #expect(sync.titleChanged("Home", url: "http://localhost:1/", daemon: Self.tab("http://localhost:1/", "Home")) == nil)
        #expect(sync.titleChanged("  ", url: "http://localhost:1/", daemon: Self.tab("http://localhost:1/")) == nil)
        // Navigated here; the daemon hasn't echoed the URL yet.
        _ = sync.committed("http://localhost:1/docs", fromDaemon: false, daemon: Self.tab("http://localhost:1/"))
        #expect(sync.titleChanged("Docs", url: "http://localhost:1/docs", daemon: Self.tab("http://localhost:1/"))
            == BrowserUpdateParams(tabID: Self.id, url: "http://localhost:1/docs", title: "Docs"))
    }

    @Test func nonWebCommitsAreNotReported() {
        var sync = BrowserSync()
        #expect(sync.committed("about:blank", fromDaemon: false, daemon: Self.tab("")) == nil)
    }
}

@Suite struct BrowserTitleCoalescerTests {
    static let id = BrowserTabID(host: HostID(rawValue: "h"), local: "b")
    static func title(_ title: String, _ url: String = "http://localhost:1/") -> BrowserUpdateParams {
        BrowserUpdateParams(tabID: id, url: url, title: title)
    }

    @Test func titlesInOneWindowGoOutOnceAsTheLatest() {
        var titles = BrowserTitleCoalescer()
        let start = Date(timeIntervalSince1970: 1000)
        #expect(titles.submit(Self.title("Loading"), now: start) == start.addingTimeInterval(BrowserTitleCoalescer.interval))
        #expect(titles.submit(Self.title("Loading."), now: start.addingTimeInterval(0.1)) == nil)
        #expect(titles.submit(Self.title("Home"), now: start.addingTimeInterval(0.4)) == nil)
        #expect(titles.flush() == Self.title("Home"))
        #expect(titles.flush() == nil)
        // The next change opens a new window.
        let later = start.addingTimeInterval(2)
        #expect(titles.submit(Self.title("Docs"), now: later) == later.addingTimeInterval(BrowserTitleCoalescer.interval))
    }

    @Test func aCommitElsewhereDropsAPendingTitle() {
        var titles = BrowserTitleCoalescer()
        let start = Date(timeIntervalSince1970: 1000)
        _ = titles.submit(Self.title("Home"), now: start)
        titles.committed("http://localhost:1/")
        #expect(titles.pending == Self.title("Home"))
        titles.committed("http://localhost:1/docs")
        #expect(titles.pending == nil)
        // The window already scheduled still flushes the next title.
        #expect(titles.submit(Self.title("Docs", "http://localhost:1/docs"), now: start.addingTimeInterval(0.1)) == nil)
        #expect(titles.flush() == Self.title("Docs", "http://localhost:1/docs"))
    }

    @Test func aTitleBackToTheDaemonsOneDropsTheStalePendingTitle() {
        var sync = BrowserSync()
        var titles = BrowserTitleCoalescer()
        let daemon = BrowserSyncTests.tab("http://localhost:1/", "Home")
        _ = sync.receive("http://localhost:1/")
        _ = sync.committed("http://localhost:1/", fromDaemon: true, daemon: daemon)
        let start = Date(timeIntervalSince1970: 1000)
        for title in ["Loading…", "Home"] {
            if let update = sync.titleChanged(title, url: "http://localhost:1/", daemon: daemon) {
                _ = titles.submit(update, now: start)
            } else {
                titles.titleUnchanged(url: "http://localhost:1/")
            }
        }
        #expect(titles.flush() == nil)
    }
}
