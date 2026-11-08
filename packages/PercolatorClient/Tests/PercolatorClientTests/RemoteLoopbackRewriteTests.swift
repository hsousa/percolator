import Foundation
import Testing
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct RemoteLoopbackRewriteTests {
    private let rewrite = RemoteLoopbackRewrite(forwards: [3000: 55000, 80: 55001, 443: 55002, 5173: 55003, 65535: 55004])

    private func forwarded(_ text: String) -> String? { rewrite.forwarded(URL(string: text)!)?.absoluteString }
    private func original(_ text: String) -> String? { rewrite.original(URL(string: text)!)?.absoluteString }

    // MARK: remotePort(of:)

    @Test(arguments: [
        ("http://localhost:3000/", UInt16(3000)), ("http://127.0.0.1:8080", 8080), ("http://127.5.6.7:9", 9),
        ("http://[::1]:3000/x", 3000), ("https://localhost/", 443), ("http://localhost", 80),
        ("http://app.localhost:3000/", 3000), ("HTTP://LOCALHOST:3000", 3000), ("http://localhost.:3000/", 3000),
        ("http://user:pw@localhost:3000/", 3000), ("http://localhost:65535/", 65535),
    ])
    func loopbackURLsNameTheirRemotePort(text: String, expected: UInt16) {
        #expect(RemoteLoopbackRewrite.remotePort(of: URL(string: text)!) == expected)
    }

    /// Edge: not loopback, not http(s), or port 0: nothing to forward.
    @Test(arguments: [
        "http://example.com:3000/", "http://192.168.1.5:3000/", "http://studio.local:3000/", "http://0.0.0.0:3000/",
        "http://[::ffff:127.0.0.1]:3000/", "http://128.0.0.1:3000/", "ftp://localhost:21/", "file:///tmp/x", "about:blank",
        "ws://localhost:3000/", "http://localhost:0/", "http://notlocalhost:3000/", "http://localhost.evil.com:3000/",
    ])
    func everythingElseHasNoRemotePort(text: String) {
        #expect(RemoteLoopbackRewrite.remotePort(of: URL(string: text)!) == nil)
    }

    // MARK: forwarded

    @Test func onlyHostAndPortChange() {
        #expect(forwarded("http://localhost:3000/a/b?x=1&y=2#frag") == "http://localhost:55000/a/b?x=1&y=2#frag")
        #expect(forwarded("http://127.0.0.1:3000/") == "http://127.0.0.1:55000/")
        #expect(forwarded("https://localhost/x") == "https://localhost:55002/x")
        #expect(forwarded("http://localhost/") == "http://localhost:55001/")
        #expect(forwarded("http://localhost:65535/") == "http://localhost:55004/")
    }

    @Test func otherLoopbackSpellingsBecome127_0_0_1ExceptLocalhostNames() {
        #expect(forwarded("http://127.7.8.9:3000/") == "http://127.0.0.1:55000/")
        #expect(forwarded("http://[::1]:3000/p") == "http://127.0.0.1:55000/p")
        #expect(forwarded("http://app.localhost:3000/") == "http://app.localhost:55000/")
        #expect(forwarded("http://LOCALHOST:3000/") == "http://localhost:55000/")
        #expect(forwarded("http://localhost.:3000/") == "http://localhost.:55000/")
    }

    /// Edge: userinfo, percent-encoding, empty and odd paths survive untouched.
    @Test func oddPartsSurvive() {
        #expect(forwarded("http://user:p%40ss@localhost:3000/a%20b?q=%C3%A9#x%20y") == "http://user:p%40ss@localhost:55000/a%20b?q=%C3%A9#x%20y")
        #expect(forwarded("http://localhost:3000") == "http://localhost:55000")
        #expect(forwarded("http://localhost:3000?q=1") == "http://localhost:55000?q=1")
        #expect(forwarded("http://localhost:3000/#") == "http://localhost:55000/#")
        #expect(forwarded("http://localhost:3000//a//b/") == "http://localhost:55000//a//b/")
        // A stray `%`: Foundation's parse already makes it `%25` (`url.absoluteString` is the oracle); the rewrite adds nothing.
        let stray = URL(string: "http://localhost:3000/a%b?c=%zz#%f")!
        #expect(rewrite.forwarded(stray)?.absoluteString == stray.absoluteString.replacingOccurrences(of: ":3000/", with: ":55000/"))
    }

    // MARK: hostile authorities (a page on the host can hand the tab any link)

    /// Security: only a genuine loopback authority is rewritten. Judged on the host as written: any `%` in it is refused
    /// (decoded `evil.com/.localhost` or `a@x.localhost` would otherwise land in the rewritten authority), so are
    /// percent-encoded letters (`local%68ost`), lookalikes, userinfo tricks and non-canonical IPv4 forms.
    @Test(arguments: [
        "http://evil.com%2F.localhost:3000/x", "http://a%40x.localhost:3000/", "http://local%68ost:3000/",
        "http://localhost:3000@evil.com/", "http://localhost%2F@evil.com/", "http://localhost:3000\\@evil.com/",
        "http://localhost.evil.com:3000/", "http://xlocalhost:3000/", "http://127.0.0.1.evil.com/", "http://0x7f.1/",
        "http://2130706433:3000/", "http://127.0.0.01:3000/", "http://0177.0.0.1:3000/", "http://127.1:3000/",
        "http://[::1%25lo0]:3000/", "http://[0:0:0:0:0:0:0:1]:3000/", "http://localhost%00:3000/", "http://a..localhost:3000/",
        "http://.localhost:3000/", "http://localhost..:3000/", "http://a_b.localhost:3000/", "http://127.0.0.1%2F.evil.com:3000/",
    ])
    func hostileAuthoritiesGoDirect(text: String) throws {
        let url = try #require(URL(string: text))
        #expect(RemoteLoopbackRewrite.remotePort(of: url) == nil)
        #expect(rewrite.forwarded(url) == nil)
        #expect(rewrite.classify(url) == .direct)
        // The same authority on a leased local port is no forward URL either.
        var onLocal = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        onLocal.port = 55000
        #expect(onLocal.url.flatMap { rewrite.original($0) } == nil)
        #expect(!BrowserURL.isLoopback(text))
    }

    /// Edge: Foundation reads `evil.com\@localhost` as userinfo `evil.com%5C` on host `localhost` (WebKit hands over
    /// canonical URLs, so a page can't make it mean `evil.com`): rewritten, and the output's host is localhost.
    @Test func aBackslashBeforeTheAtStaysUserinfoOnLocalhost() throws {
        let there = try #require(rewrite.forwarded(URL(string: "http://evil.com\\@localhost:3000/")!))
        #expect(there.absoluteString == "http://evil.com%5C@localhost:55000/")
        #expect(URLComponents(url: there, resolvingAgainstBaseURL: false)?.host == "localhost")
    }

    @Test func caseTrailingDotAndUserinfoOnTrueLoopbackStillWork() {
        #expect(RemoteLoopbackRewrite.remotePort(of: URL(string: "HTTP://LOCALHOST:3000/")!) == 3000)
        #expect(forwarded("HTTP://LOCALHOST:3000/") == "HTTP://localhost:55000/")
        #expect(forwarded("http://App.LocalHost:3000/") == "http://app.localhost:55000/")
        #expect(forwarded("http://localhost.:3000/") == "http://localhost.:55000/")
        #expect(forwarded("http://127.0.0.1.:3000/") == "http://127.0.0.1:55000/")
        #expect(forwarded("http://u:p@localhost:3000/x") == "http://u:p@localhost:55000/x")
        #expect(forwarded("http://u%40v@127.0.0.1:3000/") == "http://u%40v@127.0.0.1:55000/")
        #expect(original("http://u:p@localhost:55000/x") == "http://u:p@localhost:3000/x")
    }

    /// Edge: no forward for the port (or not loopback, or not http): nil, so the caller leaves the URL alone.
    @Test func unknownPortsAndOtherHostsAreNotRewritten() {
        #expect(forwarded("http://localhost:3999/") == nil)
        #expect(forwarded("http://example.com:3000/") == nil)
        #expect(forwarded("ftp://localhost:3000/") == nil)
        #expect(forwarded("http://[::ffff:127.0.0.1]:3000/") == nil)
    }

    // MARK: original

    @Test func aForwardURLMapsBackToTheRemotePort() {
        #expect(original("http://localhost:55000/a/b?x=1#f") == "http://localhost:3000/a/b?x=1#f")
        #expect(original("http://127.0.0.1:55003/") == "http://127.0.0.1:5173/")
        #expect(original("http://app.localhost:55000/") == "http://app.localhost:3000/")
        // Numeric spellings come back normalised.
        #expect(original("http://[::1]:55000/x") == "http://127.0.0.1:3000/x")
        #expect(original("http://127.4.5.6:55000/") == "http://127.0.0.1:3000/")
        // The scheme's default port is elided.
        #expect(original("http://localhost:55001/p") == "http://localhost/p")
        #expect(original("https://localhost:55002/p") == "https://localhost/p")
    }

    /// Edge: unknown local ports, other hosts and garbage are left alone.
    @Test func unknownLocalPortsAndOtherHostsAreLeftAlone() {
        #expect(original("http://localhost:55999/") == nil)
        #expect(original("http://example.com:55000/") == nil)
        #expect(original("http://localhost/") == nil)
        #expect(rewrite.original("not a url at all") == "not a url at all")
        #expect(rewrite.original("http://localhost:55999/x") == "http://localhost:55999/x")
        #expect(rewrite.original("") == "")
        #expect(rewrite.original("about:blank") == "about:blank")
    }

    @Test func theStringFormMapsBackAndKeepsAnythingElseVerbatim() {
        #expect(rewrite.original("http://localhost:55000/a?b=c") == "http://localhost:3000/a?b=c")
        #expect(RemoteLoopbackRewrite().original("http://localhost:55000/") == "http://localhost:55000/")
    }

    // MARK: classify

    @Test func classifyTellsDirectForwardedAndToForward() {
        #expect(rewrite.classify(URL(string: "http://example.com/")!) == .direct)
        #expect(rewrite.classify(URL(string: "about:blank")!) == .direct)
        #expect(rewrite.classify(URL(string: "http://localhost:55000/")!) == .alreadyForwarded)
        #expect(rewrite.classify(URL(string: "http://127.0.0.1:55003/x")!) == .alreadyForwarded)
        #expect(rewrite.classify(URL(string: "http://localhost:3000/login")!) == .forward(remotePort: 3000))
        #expect(rewrite.classify(URL(string: "http://localhost:4000/")!) == .forward(remotePort: 4000))
    }

    /// Edge (documented): a remote port equal to a leased local port reads as already forwarded.
    @Test func aRemotePortEqualToALeasedLocalPortReadsAsForwarded() {
        let collide = RemoteLoopbackRewrite(forwards: [3000: 55000])
        #expect(collide.classify(URL(string: "http://localhost:55000/")!) == .alreadyForwarded)
    }

    // MARK: round trip

    /// A fixed corpus plus 2000 generated URLs over genuine and hostile authorities. Genuine: the output's parsed host is
    /// exactly the expected loopback spelling and `original(forwarded(u)) == u` (host normalised where it is). Hostile:
    /// never rewritten, never classified as loopback.
    @Test func forwardedThenOriginalIsTheIdentity() throws {
        var generator = SeededGenerator(seed: 0xC0FFEE)
        // (authority before the port, host the rewrite must emit; nil = hostile, must stay direct)
        let authorities: [(String, String?)] = [
            ("localhost", "localhost"), ("127.0.0.1", "127.0.0.1"), ("app.localhost", "app.localhost"),
            ("a.b.localhost", "a.b.localhost"), ("LOCALHOST", "localhost"), ("localhost.", "localhost."),
            ("127.3.4.5", "127.0.0.1"), ("[::1]", "127.0.0.1"), ("u:p@localhost", "localhost"), ("x%40y@127.0.0.1", "127.0.0.1"),
            ("evil.com%2F.localhost", nil), ("a%40x.localhost", nil), ("local%68ost", nil), ("localhost:1@evil.com", nil),
            ("localhost%2F@evil.com", nil), ("localhost.evil.com", nil), ("xlocalhost", nil), ("127.0.0.1.evil.com", nil),
            ("0x7f.1", nil), ("2130706433", nil), ("[::ffff:127.0.0.1]", nil), ("evil.com", nil), ("a_b.localhost", nil),
            ("127.0.0.01", nil), ("[::1%25lo0]", nil), ("a..localhost", nil),
        ]
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz0123456789-._~%2F@:")
        func piece(_ max: Int) -> String { String((0..<Int.random(in: 0...max, using: &generator)).map { _ in alphabet.randomElement(using: &generator)! }) }
        var genuine = 0
        var hostile = 0
        for _ in 0..<2000 {
            let remote = UInt16.random(in: 1024...60000, using: &generator)
            let local = remote &+ 1 == 0 ? 2 : remote &+ 1
            let mapping = RemoteLoopbackRewrite(forwards: [remote: local])
            let scheme = Bool.random(using: &generator) ? "http" : "https"
            let (authority, expected) = authorities.randomElement(using: &generator)!
            var text = "\(scheme)://\(authority):\(remote)/\(piece(12))"
            if Bool.random(using: &generator) { text += "?\(piece(10))=\(piece(6))" }
            if Bool.random(using: &generator) { text += "#\(piece(8))" }
            guard let url = URL(string: text) else { continue }
            let there = mapping.forwarded(url)
            guard let expected else {
                hostile += 1
                #expect(there == nil, "\(text)")
                #expect(mapping.classify(url) == .direct, "\(text)")
                continue
            }
            genuine += 1
            let out = try #require(there.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }, "\(text)")
            #expect(out.host == expected && out.percentEncodedHost == expected && out.port == Int(local), "\(text)")
            let back = there.flatMap { mapping.original($0) }
            if authority == expected || authority.hasSuffix("@" + expected) {
                // Compared with `url.absoluteString`: Foundation itself normalises a stray `%` (`p%` -> `p%25`) when parsing `text`.
                #expect(back?.absoluteString == url.absoluteString, "\(text)")
            } else {
                let parts = back.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
                #expect(parts?.host == expected && parts?.port == Int(remote), "\(text)")
                #expect(parts?.percentEncodedPath == URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath, "\(text)")
            }
        }
        #expect(genuine > 500 && hostile > 500)
        for (text, normalised) in [("http://[::1]:3000/x", "http://127.0.0.1:3000/x"), ("http://127.9.9.9:3000/", "http://127.0.0.1:3000/")] {
            let mapping = RemoteLoopbackRewrite(forwards: [3000: 55000])
            let back = mapping.forwarded(URL(string: text)!).flatMap { mapping.original($0) }
            #expect(back?.absoluteString == normalised)
        }
    }
}

struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
