import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct BrowserSyncTests {
    static let id = BrowserTabID(host: HostID(rawValue: "h"), local: "b")
    static func tab(_ url: String, _ title: String? = nil) -> BrowserTab { BrowserTab(id: id, url: url, title: title) }

    @Test func aDaemonURLLoadsOnceAndATitleOnlyChangeLoadsNothing() {
        var sync = BrowserSync()
        #expect(sync.receive("http://localhost:1/") == true)
        #expect(sync.receive("http://localhost:1/") == false)
        #expect(sync.committed("http://localhost:1/", daemon: Self.tab("http://localhost:1/")) == nil)
        #expect(sync.receive("http://localhost:1/") == false)
    }

    @Test func aTitleOnlyEventAfterThePersonNavigatedDoesNotReloadTheDaemonURL() {
        var sync = BrowserSync()
        #expect(sync.receive("http://localhost:1/") == true)
        _ = sync.committed("http://localhost:1/docs", daemon: Self.tab("http://localhost:1/"))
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
        let update = sync.committed("http://localhost:1/docs", daemon: Self.tab("http://localhost:1/"))
        #expect(update == BrowserUpdateParams(tabID: Self.id, url: "http://localhost:1/docs"))
        #expect(sync.receive("http://localhost:1/docs") == false)
    }

    @Test func aLateEchoOfAnEarlierReportLoadsNothing() {
        var sync = BrowserSync()
        _ = sync.receive("http://localhost:1/a")
        let daemon = Self.tab("http://localhost:1/a")
        #expect(sync.committed("http://localhost:1/b", daemon: daemon) != nil)
        #expect(sync.committed("http://localhost:1/c", daemon: daemon) != nil)
        #expect(sync.receive("http://localhost:1/b") == false)
        #expect(sync.receive("http://localhost:1/c") == false)
        // Both echoes consumed: another client's later move back to b loads.
        #expect(sync.receive("http://localhost:1/b") == true)
    }

    @Test func anInstantClientSideRedirectIsNotUndoneByItsFirstEcho() {
        var sync = BrowserSync()
        let daemon = Self.tab("")
        // Typed /start; the page replaced itself with /home at once: two commits, two reports.
        #expect(sync.committed("http://localhost:1/start", daemon: daemon) != nil)
        #expect(sync.committed("http://localhost:1/home", daemon: daemon) != nil)
        #expect(sync.receive("http://localhost:1/start") == false)
        #expect(sync.receive("http://localhost:1/home") == false)
    }

    @Test func pendingEchoesAreBounded() {
        var sync = BrowserSync()
        let daemon = Self.tab("")
        for index in 0..<20 { _ = sync.committed("http://localhost:1/\(index)", daemon: daemon) }
        #expect(sync.unechoed.count == BrowserSync.maxUnechoed)
        #expect(sync.unechoed.last == "http://localhost:1/19")
    }

    @Test func aForeignLoadBetweenAReportAndItsEchoStillFollowsTheDaemonsFinalState() {
        var sync = BrowserSync()
        _ = sync.receive("http://localhost:1/a")
        _ = sync.committed("http://localhost:1/b", daemon: Self.tab("http://localhost:1/a"))
        // Another client's X reached the daemon first; B (the daemon's final state) comes after.
        #expect(sync.receive("http://localhost:1/x") == true)
        #expect(sync.receive("http://localhost:1/b") == true)
    }

    @Test func anotherClientsNavigationIsLoaded() {
        var sync = BrowserSync()
        _ = sync.receive("http://localhost:1/")
        #expect(sync.receive("http://localhost:1/other") == true)
    }

    @Test func aRedirectOfADaemonLoadReportsTheFinalURLWithoutATitle() {
        var sync = BrowserSync()
        let daemon = Self.tab("http://localhost:1/", "Home")
        #expect(sync.receive(daemon.url) == true)
        #expect(sync.committed("http://localhost:1/login", daemon: daemon)
            == BrowserUpdateParams(tabID: Self.id, url: "http://localhost:1/login"))
        // The final page's title is reported next (the daemon's title belongs to the old URL).
        #expect(sync.titleChanged("Log In", url: "http://localhost:1/login", daemon: daemon)
            == BrowserUpdateParams(tabID: Self.id, url: "http://localhost:1/login", title: "Log In"))
    }

    @Test func theEchoOfAReportedRedirectLoadsNothing() {
        var sync = BrowserSync()
        let daemon = Self.tab("http://localhost:1/")
        _ = sync.receive(daemon.url)
        _ = sync.committed("http://localhost:1/login", daemon: daemon)
        #expect(sync.lastSent == "http://localhost:1/login")
        #expect(sync.receive("http://localhost:1/login") == false)
        #expect(sync.unechoed.isEmpty)
    }

    @Test func aDaemonLoadThatCommitsItsOwnURLReportsNothingEvenWithAnImpliedSlash() {
        var sync = BrowserSync()
        #expect(sync.committed("http://localhost:1/", daemon: Self.tab("http://localhost:1")) == nil)
        #expect(sync.committed("http://localhost:1/a", daemon: Self.tab("http://localhost:1/a")) == nil)
    }

    @Test(arguments: [
        ("http://h/?x=1", "http://h?x=1"),
        ("http://h/#f", "http://h#f"),
        ("http://example.com/", "http://Example.com/"),
        ("http://h/", "http://h:80"),
        ("https://h/", "https://h:443/"),
        ("http://[::1]/", "http://[::1]:80"),
        ("http://[::1]:80/", "http://[::1]/"),
    ])
    func anEquivalentCommittedURLReportsNothing(committed: String, daemon: String) {
        var sync = BrowserSync()
        #expect(sync.committed(committed, daemon: Self.tab(daemon)) == nil)
    }

    @Test(arguments: [
        ("http://h/a", "http://h"),
        ("http://h/?x=2", "http://h/?x=1"),
        ("http://h/#b", "http://h/#a"),
        ("http://h:81/", "http://h/"),
        ("https://h/", "http://h/"),
        ("http://[::1]:81/", "http://[::1]/"),
    ])
    func aRealRedirectIsStillReported(committed: String, daemon: String) {
        var sync = BrowserSync()
        #expect(sync.committed(committed, daemon: Self.tab(daemon)) == BrowserUpdateParams(tabID: Self.id, url: committed))
    }

    @Test func aRedirectToANonWebURLIsNotReported() {
        var sync = BrowserSync()
        #expect(sync.committed("about:blank", daemon: Self.tab("http://localhost:1/")) == nil)
    }

    @Test func aReloadOfTheDaemonURLReportsNothing() {
        var sync = BrowserSync()
        _ = sync.receive("http://localhost:1/")
        #expect(sync.committed("http://localhost:1/", daemon: Self.tab("http://localhost:1/")) == nil)
    }

    @Test func aFailedLoadThePersonTypedIsReported() {
        var sync = BrowserSync()
        let update = sync.failed("http://localhost:5174/", daemon: Self.tab(""))
        #expect(update == BrowserUpdateParams(tabID: Self.id, url: "http://localhost:5174/"))
        #expect(sync.failed("http://localhost:5174/", daemon: Self.tab("http://localhost:5174/")) == nil)
    }

    @Test func aTitleIsReportedForTheDaemonsURLOrTheOneThisClientReported() {
        var sync = BrowserSync()
        _ = sync.receive("http://localhost:1/")
        #expect(sync.titleChanged("Home", url: "http://localhost:1/", daemon: Self.tab("http://localhost:1/"))
            == BrowserUpdateParams(tabID: Self.id, url: "http://localhost:1/", title: "Home"))
        #expect(sync.titleChanged("Home", url: "http://localhost:1/", daemon: Self.tab("http://localhost:1/", "Home")) == nil)
        #expect(sync.titleChanged("  ", url: "http://localhost:1/", daemon: Self.tab("http://localhost:1/")) == nil)
        // Navigated here; the daemon hasn't echoed the URL yet.
        _ = sync.committed("http://localhost:1/docs", daemon: Self.tab("http://localhost:1/"))
        #expect(sync.titleChanged("Docs", url: "http://localhost:1/docs", daemon: Self.tab("http://localhost:1/"))
            == BrowserUpdateParams(tabID: Self.id, url: "http://localhost:1/docs", title: "Docs"))
    }

    @Test(arguments: [
        ("http://localhost:3000", "http://localhost:3000/"),
        ("http://localhost:3000?x=1", "http://localhost:3000/?x=1"),
        ("http://localhost:3000#f", "http://localhost:3000/#f"),
    ])
    func aTitleForTheDaemonsPageInAnotherSpellingIsReportedUnderTheDaemonsURL(daemonURL: String, pageURL: String) {
        var sync = BrowserSync()
        #expect(sync.receive(daemonURL) == true)
        #expect(sync.committed(pageURL, daemon: Self.tab(daemonURL)) == nil)
        // The daemon drops a titled update whose URL text differs from the tab's: report it under the daemon's spelling.
        #expect(sync.titleChanged("Home", url: pageURL, daemon: Self.tab(daemonURL))
            == BrowserUpdateParams(tabID: Self.id, url: daemonURL, title: "Home"))
        #expect(sync.titleChanged("Home", url: pageURL, daemon: Self.tab(daemonURL, "Home")) == nil)
    }

    @Test func aDaemonURLThatRedirectsAnewOnEachLoadIsReportedOnce() {
        var sync = BrowserSync()
        let start = "http://localhost:1/start"
        #expect(sync.receive(start) == true)
        #expect(sync.committed("http://localhost:1/r1", daemon: Self.tab(start))
            == BrowserUpdateParams(tabID: Self.id, url: "http://localhost:1/r1"))
        // Another client moved the tab elsewhere, then back to the same daemon URL; this load redirects somewhere new.
        #expect(sync.receive("http://localhost:1/other") == true)
        #expect(sync.committed("http://localhost:1/other", daemon: Self.tab("http://localhost:1/other")) == nil)
        #expect(sync.receive(start) == true)
        #expect(sync.committed("http://localhost:1/r2", daemon: Self.tab(start)) == nil)
        #expect(sync.known == "http://localhost:1/r2")
        // A different daemon URL that redirects is reported again.
        let next = "http://localhost:1/next"
        #expect(sync.receive(next) == true)
        #expect(sync.committed("http://localhost:1/r3", daemon: Self.tab(next))
            == BrowserUpdateParams(tabID: Self.id, url: "http://localhost:1/r3"))
    }

    @Test func thePersonsNavigationsAreNeverBoundedByTheRedirectRule() {
        var sync = BrowserSync()
        let start = "http://localhost:1/start"
        #expect(sync.receive(start) == true)
        #expect(sync.committed("http://localhost:1/r1", daemon: Self.tab(start)) != nil)
        // The echo hasn't arrived: the daemon still says start. The person's own navigations still go out.
        #expect(sync.committed("http://localhost:1/a", daemon: Self.tab(start)) != nil)
        #expect(sync.committed("http://localhost:1/b", daemon: Self.tab(start)) != nil)
    }

    @Test func aRedirectedDaemonLoadReportsItsFinalURLAndTheTitleFollowsForIt() {
        var sync = BrowserSync()
        let a = "http://localhost:1/a"
        let b = "http://localhost:1/b"
        #expect(sync.receive(a) == true)
        #expect(sync.committed(b, daemon: Self.tab(a)) == BrowserUpdateParams(tabID: Self.id, url: b))
        // Before the echo the daemon still says A: the title goes out for B.
        #expect(sync.titleChanged("B page", url: b, daemon: Self.tab(a))
            == BrowserUpdateParams(tabID: Self.id, url: b, title: "B page"))
        // After the echo the daemon says B: the title is judged against it.
        #expect(sync.receive(b) == false)
        #expect(sync.titleChanged("B page", url: b, daemon: Self.tab(b))
            == BrowserUpdateParams(tabID: Self.id, url: b, title: "B page"))
        #expect(sync.titleChanged("B page", url: b, daemon: Self.tab(b, "B page")) == nil)
    }

    @Test func aSecondDaemonOpenOfTheSameURLAfterItsRedirectLoadsButReportsNothingAgain() {
        var sync = BrowserSync()
        let a = "http://localhost:1/a"
        let b = "http://localhost:1/b"
        _ = sync.receive(a)
        #expect(sync.committed(b, daemon: Self.tab(a)) != nil)
        #expect(sync.receive(b) == false)
        // The agent opens A again on the same tab: the daemon moves to A while this client shows B.
        #expect(sync.receive(a) == true)
        #expect(sync.committed(b, daemon: Self.tab(a)) == nil)
        #expect(sync.known == b)
        // A later, different daemon open that redirects is reported again.
        let c = "http://localhost:1/c"
        let d = "http://localhost:1/d"
        #expect(sync.receive(c) == true)
        #expect(sync.committed(d, daemon: Self.tab(c)) == BrowserUpdateParams(tabID: Self.id, url: d))
    }

    @Test func aDaemonLoadWhoseRedirectTargetFailsReportsTheTarget() {
        var sync = BrowserSync()
        let a = "http://localhost:1/a"
        _ = sync.receive(a)
        #expect(sync.failed("http://localhost:1/gone", daemon: Self.tab(a))
            == BrowserUpdateParams(tabID: Self.id, url: "http://localhost:1/gone"))
        // A daemon load of the daemon's own URL that fails has nothing new to report.
        var plain = BrowserSync()
        _ = plain.receive(a)
        #expect(plain.failed(a, daemon: Self.tab(a)) == nil)
    }

    @Test func aPersonsNavigationAfterADaemonLoadIsReportedOnceNotAsARedirect() {
        var sync = BrowserSync()
        let a = "http://localhost:1/a"
        let docs = "http://localhost:1/docs"
        _ = sync.receive(a)
        #expect(sync.committed(a, daemon: Self.tab(a)) == nil)
        #expect(sync.committed(docs, daemon: Self.tab(a)) == BrowserUpdateParams(tabID: Self.id, url: docs))
        #expect(sync.unechoed == [docs])
        #expect(sync.redirectReportedFor == nil)
        #expect(sync.receive(docs) == false)
        #expect(sync.committed(docs, daemon: Self.tab(docs)) == nil)
    }

    @Test func nonWebCommitsAreNotReported() {
        var sync = BrowserSync()
        #expect(sync.committed("about:blank", daemon: Self.tab("")) == nil)
    }
}

@Suite(.timeLimit(.minutes(1))) struct BrowserTitleCoalescerTests {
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

    @Test func aPendingTitleUnderTheDaemonsSpellingSurvivesACommitOfTheSamePage() {
        var titles = BrowserTitleCoalescer()
        _ = titles.submit(Self.title("Home", "http://localhost:3000"), now: Date(timeIntervalSince1970: 1000))
        titles.committed("http://localhost:3000/")
        #expect(titles.pending == Self.title("Home", "http://localhost:3000"))
        titles.committed("http://localhost:3000/docs")
        #expect(titles.pending == nil)
    }

    @Test func anUnchangedTitleInAnotherSpellingDropsThePendingOne() {
        var titles = BrowserTitleCoalescer()
        _ = titles.submit(Self.title("Loading", "http://localhost:3000"), now: Date(timeIntervalSince1970: 1000))
        titles.titleUnchanged(url: "http://localhost:3000/")
        #expect(titles.flush() == nil)
    }

    @Test func aTitleBackToTheDaemonsOneDropsTheStalePendingTitle() {
        var sync = BrowserSync()
        var titles = BrowserTitleCoalescer()
        let daemon = BrowserSyncTests.tab("http://localhost:1/", "Home")
        _ = sync.receive("http://localhost:1/")
        _ = sync.committed("http://localhost:1/", daemon: daemon)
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
