import Testing
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct BrowserNavigationTests {
    @Test func webAndAboutPagesLoadInTheMainFrame() {
        for url in ["http://localhost:5173/", "https://example.com/a", "HTTPS://EXAMPLE.COM", "about:blank", "about:srcdoc"] {
            #expect(BrowserNavigation.decide(url: url, isMainFrame: true, isLinkActivated: false) == .allow, "\(url)")
        }
    }

    @Test func otherSchemesNeverLoadInTheMainFrame() {
        for url in ["file:///etc/passwd", "javascript:alert(1)", "data:text/html,hi", "blob:https://a.test/1", "mailto:a@b.c", "ftp://a.test", ""] {
            #expect(BrowserNavigation.decide(url: url, isMainFrame: true, isLinkActivated: false) == .cancel, "\(url)")
        }
    }

    @Test func aClickedLinkToAnExternalSchemeOpensOutside() {
        for url in ["mailto:a@b.c", "tel:+351123", "MAILTO:a@b.c"] {
            #expect(BrowserNavigation.decide(url: url, isMainFrame: true, isLinkActivated: true) == .openExternally, "\(url)")
        }
        for url in ["file:///etc/passwd", "javascript:alert(1)", "data:text/html,hi", "blob:https://a.test/1", "percolator://session?id=h:s",
                    "percolator-dev://x", "nonsense", "vscode://file/x", "facetime://a", "ssh://h", "x-apple.systempreferences:"] {
            #expect(BrowserNavigation.decide(url: url, isMainFrame: true, isLinkActivated: true) == .cancel, "\(url)")
        }
    }

    @Test func subframesAreTheirPagesBusiness() {
        #expect(BrowserNavigation.decide(url: "data:text/html,hi", isMainFrame: false, isLinkActivated: false) == .allow)
        #expect(BrowserNavigation.decide(url: "blob:https://a.test/1", isMainFrame: false, isLinkActivated: false) == .allow)
    }

    @Test func aPopupLoadsInTheTabOnlyForAWebPage() {
        #expect(BrowserNavigation.popup(url: "https://example.com/", isLinkActivated: false) == .allow)
        for url in ["file:///etc/passwd", "javascript:alert(1)", "about:blank", "data:text/html,hi", "mailto:a@b.c"] {
            #expect(BrowserNavigation.popup(url: url, isLinkActivated: false) == .cancel, "\(url)")
        }
        #expect(BrowserNavigation.popup(url: "mailto:a@b.c", isLinkActivated: true) == .openExternally)
        #expect(BrowserNavigation.popup(url: "file:///etc/passwd", isLinkActivated: true) == .cancel)
    }
}
