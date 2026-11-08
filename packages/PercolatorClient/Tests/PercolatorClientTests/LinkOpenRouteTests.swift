import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct LinkOpenModeTests {
    @Test func defaultIsSessionBrowser() {
        #expect(LinkOpenMode.default == .sessionBrowser)
        #expect(LinkOpenMode(stored: nil) == .sessionBrowser)
        #expect(LinkOpenMode(stored: "garbage") == .sessionBrowser)
        #expect(LinkOpenMode(stored: "systemBrowser") == .systemBrowser)
        #expect(LinkOpenMode(stored: "sessionBrowser") == .sessionBrowser)
        #expect(LinkOpenMode.storageKey == "linkOpenMode")
    }
}

@Suite(.timeLimit(.minutes(1))) struct LinkOpenRouteTests {
    static let host = HostID(rawValue: "h")
    static func tab(_ local: String, _ url: String) -> BrowserTab { BrowserTab(id: id(local), url: url) }
    static func id(_ local: String) -> BrowserTabID { BrowserTabID(host: host, local: local) }
    static func url(_ text: String) -> URL { URL(string: text)! }
    static func route(_ text: String, mode: LinkOpenMode = .sessionBrowser, command: Bool = false, tabs: [BrowserTab] = []) -> LinkOpenRoute {
        LinkOpenRoute.decide(url: url(text), mode: mode, commandDown: command, tabs: tabs)
    }

    @Test func plainClickFollowsTheMode() {
        let link = Self.url("http://localhost:3000/a")
        #expect(Self.route(link.absoluteString) == .openNew(link))
        #expect(Self.route(link.absoluteString, mode: .systemBrowser) == .system(link))
    }

    @Test func commandClickFlipsTheMode() {
        let link = Self.url("http://localhost:3000/a")
        #expect(Self.route(link.absoluteString, command: true) == .system(link))
        #expect(Self.route(link.absoluteString, mode: .systemBrowser, command: true) == .openNew(link))
    }

    @Test func aSameOriginTabIsFocusedWithoutNavigatingWhenTheURLMatches() {
        let tabs = [Self.tab("a", "http://localhost:3000/a")]
        #expect(Self.route("http://localhost:3000/a", tabs: tabs) == .focusExisting(Self.id("a"), navigateTo: nil))
    }

    @Test func aSameOriginTabIsFocusedAndNavigatedWhenTheURLDiffers() {
        let tabs = [Self.tab("a", "http://localhost:3000/a")]
        #expect(Self.route("http://localhost:3000/b", tabs: tabs)
            == .focusExisting(Self.id("a"), navigateTo: Self.url("http://localhost:3000/b")))
    }

    @Test func anExactURLMatchBeatsAnEarlierSameOriginTab() {
        let tabs = [Self.tab("a", "http://localhost:3000/a"), Self.tab("b", "http://localhost:3000/b")]
        #expect(Self.route("http://localhost:3000/b", tabs: tabs) == .focusExisting(Self.id("b"), navigateTo: nil))
    }

    @Test(arguments: [
        ("http://localhost:3000", "http://localhost:3000/"),
        ("http://localhost:3000/", "http://localhost:3000"),
        ("http://Localhost:3000/", "http://localhost:3000/"),
        ("http://h?x=1", "http://h/?x=1"),
        ("http://h#f", "http://h/#f"),
        ("http://h:80/", "http://h/"),
        ("https://h/", "https://h:443"),
        ("http://[::1]/", "http://[::1]:80/"),
    ])
    func anEquivalentURLNeedsNoNavigation(tabURL: String, clicked: String) {
        let tabs = [Self.tab("a", tabURL)]
        #expect(Self.route(clicked, tabs: tabs) == .focusExisting(Self.id("a"), navigateTo: nil))
    }

    @Test(arguments: [
        ("http://localhost:3000", "http://localhost:3000/a"),
        ("http://h/?x=1", "http://h/?x=2"),
        ("http://h/#a", "http://h/#b"),
        ("http://h/", "http://h/?x=1"),
    ])
    func aDifferentPathQueryOrFragmentNavigates(tabURL: String, clicked: String) {
        let tabs = [Self.tab("a", tabURL)]
        #expect(Self.route(clicked, tabs: tabs) == .focusExisting(Self.id("a"), navigateTo: Self.url(clicked)))
    }

    @Test func aSlashlessLinkPrefersTheTabShowingThatPage() {
        let tabs = [Self.tab("a", "http://localhost:3000/a"), Self.tab("b", "http://localhost:3000/")]
        #expect(Self.route("http://localhost:3000", tabs: tabs) == .focusExisting(Self.id("b"), navigateTo: nil))
        let slashless = [Self.tab("a", "http://localhost:3000/a"), Self.tab("b", "http://localhost:3000")]
        #expect(Self.route("http://localhost:3000/", tabs: slashless) == .focusExisting(Self.id("b"), navigateTo: nil))
    }

    @Test func theFirstSameOriginTabWinsWithoutAnExactMatch() {
        let tabs = [Self.tab("a", "http://localhost:3000/a"), Self.tab("b", "http://localhost:3000/b")]
        #expect(Self.route("http://localhost:3000/c", tabs: tabs)
            == .focusExisting(Self.id("a"), navigateTo: Self.url("http://localhost:3000/c")))
    }

    @Test func aDifferentPortSchemeOrHostOpensANewTab() {
        let tabs = [Self.tab("a", "http://localhost:3000/")]
        #expect(Self.route("http://localhost:3001/", tabs: tabs) == .openNew(Self.url("http://localhost:3001/")))
        #expect(Self.route("https://localhost:3000/", tabs: tabs) == .openNew(Self.url("https://localhost:3000/")))
        #expect(Self.route("http://example.com:3000/", tabs: tabs) == .openNew(Self.url("http://example.com:3000/")))
    }

    @Test func hostIsCaseInsensitiveAndDefaultPortsEqualExplicitOnes() {
        let tabs = [Self.tab("a", "https://Example.com/x")]
        #expect(Self.route("https://example.COM:443/x", tabs: tabs) == .focusExisting(Self.id("a"), navigateTo: nil))
        #expect(Self.route("https://example.COM:443/y", tabs: tabs)
            == .focusExisting(Self.id("a"), navigateTo: Self.url("https://example.COM:443/y")))
        let http = [Self.tab("h", "http://example.com:80/")]
        #expect(Self.route("http://example.com/", tabs: http) == .focusExisting(Self.id("h"), navigateTo: nil))
        // 443 is not http's default.
        #expect(Self.route("http://example.com:443/", tabs: http) == .openNew(Self.url("http://example.com:443/")))
    }

    @Test func ipv6HostsMatch() {
        let tabs = [Self.tab("a", "http://[::1]:8080/")]
        #expect(Self.route("http://[::1]:8080/", tabs: tabs) == .focusExisting(Self.id("a"), navigateTo: nil))
        #expect(Self.route("http://[::1]:8081/", tabs: tabs) == .openNew(Self.url("http://[::1]:8081/")))
    }

    @Test func nonWebAndHostlessLinksAreIgnored() {
        for text in ["mailto:a@b.c", "file:///tmp/x", "ftp://example.com/", "javascript:alert(1)", "http:///path", "https://"] {
            #expect(Self.route(text) == .ignore, "\(text)")
            #expect(Self.route(text, mode: .systemBrowser, command: true) == .ignore, "\(text)")
        }
    }

    @Test func aSystemTargetNeverLooksAtTabs() {
        let tabs = [Self.tab("a", "http://localhost:3000/")]
        #expect(Self.route("http://localhost:3000/", mode: .systemBrowser, tabs: tabs) == .system(Self.url("http://localhost:3000/")))
    }

    @Test func tabsWithUnparsableOrEmptyURLsAreSkipped() {
        let tabs = [Self.tab("a", ""), Self.tab("b", "not a url")]
        #expect(Self.route("http://localhost:3000/", tabs: tabs) == .openNew(Self.url("http://localhost:3000/")))
    }
}
