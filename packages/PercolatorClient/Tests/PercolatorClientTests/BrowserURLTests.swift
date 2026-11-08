import Foundation
import Testing
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct BrowserURLTests {
    private func normalized(_ input: String) -> String? { BrowserURL.normalize(input)?.absoluteString }

    @Test func aSchemeIsKeptForWebAddressesOnly() {
        #expect(normalized("https://example.com/a?b=1") == "https://example.com/a?b=1")
        #expect(normalized("  http://localhost:5173/  ") == "http://localhost:5173/")
        #expect(normalized("ftp://example.com") == nil)
        #expect(normalized("file:///etc/hosts") == nil)
        #expect(normalized("http://") == nil)
    }

    @Test func localHostsGetPlainHTTP() {
        #expect(normalized("localhost") == "http://localhost")
        #expect(normalized("localhost:5173") == "http://localhost:5173")
        #expect(normalized("localhost:5173/docs") == "http://localhost:5173/docs")
        #expect(normalized("app.localhost:3000") == "http://app.localhost:3000")
        #expect(normalized("127.0.0.1:8080/x") == "http://127.0.0.1:8080/x")
        #expect(normalized("192.168.1.5") == "http://192.168.1.5")
        #expect(normalized("[::1]:3000") == "http://[::1]:3000")
        #expect(normalized("studio.local:8000") == "http://studio.local:8000")
    }

    @Test func aSchemeIsOnlyOneAtTheStartOfTheText() {
        #expect(normalized("see https://example.com") == "https://duckduckgo.com/?q=see%20https://example.com")
        #expect(normalized("localhost:3000/r?u=http://x") == "http://localhost:3000/r?u=http://x")
    }

    @Test func userinfoDoesNotHideALocalHost() {
        #expect(normalized("user@localhost:3000") == "http://user@localhost:3000")
        #expect(normalized("user:pw@192.168.1.5/x") == "http://user:pw@192.168.1.5/x")
    }

    @Test func aDottedNameGetsHTTPS() {
        #expect(normalized("example.com") == "https://example.com")
        #expect(normalized("github.com/hsousa/percolator?tab=1") == "https://github.com/hsousa/percolator?tab=1")
    }

    @Test func anythingElseIsASearch() {
        #expect(normalized("swift concurrency") == "https://duckduckgo.com/?q=swift%20concurrency")
        #expect(normalized("percolator") == "https://duckduckgo.com/?q=percolator")
        #expect(normalized("c++ & rust") == "https://duckduckgo.com/?q=c%2B%2B%20%26%20rust")
        #expect(normalized("open example.com") == "https://duckduckgo.com/?q=open%20example.com")
        #expect(normalized("   ") == nil)
    }

    @Test func hostAndPortForTitlesAndMessages() {
        #expect(BrowserURL.hostAndPort("http://localhost:5174/docs") == "localhost:5174")
        #expect(BrowserURL.hostAndPort("https://github.com/x") == "github.com")
        #expect(BrowserURL.hostAndPort("http://[::1]:3000/") == "[::1]:3000")
        #expect(BrowserURL.hostAndPort("") == nil)
    }

    @Test func displayDropsTheSchemeAndATrailingSlash() {
        #expect(BrowserURL.display("http://localhost:5173/docs") == "localhost:5173/docs")
        #expect(BrowserURL.display("https://github.com/") == "github.com")
    }

    @Test func loopbackAndWebChecks() {
        #expect(BrowserURL.isLoopback("http://localhost:1/"))
        #expect(BrowserURL.isLoopback("http://app.localhost/"))
        #expect(BrowserURL.isLoopback("http://127.0.0.2:80/"))
        #expect(BrowserURL.isLoopback("http://[::1]:80/"))
        #expect(!BrowserURL.isLoopback("http://192.168.1.5/"))
        #expect(!BrowserURL.isLoopback("https://example.com/"))
        #expect(BrowserURL.isWeb("HTTPS://example.com"))
        #expect(!BrowserURL.isWeb("about:blank"))
        #expect(!BrowserURL.isWeb(""))
    }

    /// Security (#259): judged on the host as written. Encoded bytes, lookalikes, userinfo tricks and non-canonical IPv4
    /// forms are not loopback; case and one trailing dot are.
    @Test func loopbackRefusesHostileHosts() {
        for text in ["http://evil.com%2F.localhost:3000/", "http://a%40x.localhost/", "http://local%68ost/", "http://localhost:3000@evil.com/",
                     "http://localhost.evil.com/", "http://xlocalhost/", "http://127.0.0.1.evil.com/", "http://0x7f.1/", "http://2130706433/",
                     "http://127.0.0.01/", "http://[::1%25lo0]/", "http://a..localhost/", "http://a_b.localhost/", "http://0.0.0.0/"] {
            #expect(!BrowserURL.isLoopback(text), "\(text)")
        }
        for text in ["HTTP://LOCALHOST:3000/", "http://localhost.:3000/", "http://App.Localhost/", "http://u:p@127.0.0.1/"] {
            #expect(BrowserURL.isLoopback(text), "\(text)")
        }
        #expect(BrowserURL.loopbackHost("[::1]") == "127.0.0.1")
        #expect(BrowserURL.loopbackHost("127.9.8.7.") == "127.0.0.1")
        #expect(BrowserURL.loopbackHost("App.LocalHost.") == "app.localhost.")
        #expect(BrowserURL.loopbackHost("[::1].") == nil)
        #expect(BrowserURL.loopbackHost("127.0.0.256") == nil)
    }
}
