import Foundation
import Testing
@testable import PercolatorUI

/// What a terminal or transcript link shows before it opens (#535, ADR 0007): the destination in ASCII, so a lookalike
/// host or a bidi override can't pass for another.
@Suite(.timeLimit(.minutes(1))) struct LinkDestinationTests {
    private func text(_ string: String) throws -> String {
        LinkDestination.text(for: try #require(URL(string: string)))
    }

    @Test func aPlainWebLinkShowsAsIs() throws {
        #expect(try text("https://EXAMPLE.com/a/%41?q=1#top") == "https://EXAMPLE.com/a/%41?q=1#top")
        #expect(try text("http://example.com:8080/") == "http://example.com:8080/")
    }

    @Test func aLookalikeHostShowsAsPunycodeAndItsPathPercentEncoded() throws {
        #expect(try text("https://аpple.com/путь?q=ü#frag") == "https://xn--pple-43d.com/%D0%BF%D1%83%D1%82%D1%8C?q=%C3%BC#frag")
    }

    @Test func internationalHostsShowAsPunycode() throws {
        #expect(try text("http://例え.jp/") == "http://xn--r8jz45g.jp/")
        #expect(try text("https://xn--pple-43d.com/") == "https://xn--pple-43d.com/")
    }

    @Test func aFractionSlashCannotFakeAPathBoundary() throws {
        #expect(try text("https://example.com\u{2044}evil.com/") == "https://example.xn--comevil-3d7c.com/")
    }

    @Test func bidiOverridesAndSpacesShowEscaped() throws {
        let shown = try text("https://example.com/a\u{202E}b c")
        #expect(!shown.unicodeScalars.contains { !$0.isASCII })
        #expect(shown.contains("%E2%80%AE"))
        #expect(!shown.contains(" "))
    }

    @Test func anythingNotPrintableASCIIIsEscaped() {
        #expect(LinkDestination.escaped("a\u{202E}b é\u{07}\u{7F}~") == "a%E2%80%AEb%20%C3%A9%07%7F~")
    }

    @Test func aLongUserinfoCannotPushTheHostOutOfView() throws {
        let shown = try text("https://apple.com" + String(repeating: "a", count: 400) + "@evil.com/x")
        #expect(shown == "https://…@evil.com/x")
    }

    @Test func aShortUserinfoShowsAsIs() throws {
        #expect(try text("https://apple.com@evil.com/x") == "https://apple.com@evil.com/x")
    }

    @Test func aLongPathKeepsTheHostAndBothEnds() throws {
        let path = "/start" + String(repeating: "x", count: 1_000) + "end"
        let shown = try text("https://example.com" + path)
        #expect(shown.hasPrefix("https://example.com/start"))
        #expect(shown.hasSuffix("end"))
        #expect(shown.contains("…"))
        #expect(shown.count <= LinkDestination.maxLength)
    }

    /// A scheme as long as the limit leaves no room: still shown within it, never a trap.
    @Test func aHugeSchemeStaysWithinTheLimit() throws {
        let shown = try text(String(repeating: "a", count: 400) + "://example.com/" + String(repeating: "p", count: 400))
        #expect(shown.count <= LinkDestination.maxLength)
        #expect(shown.contains("example.com"))
        let opaque = try text(String(repeating: "b", count: 400) + ":" + String(repeating: "q", count: 400))
        #expect(opaque.count <= LinkDestination.maxLength)
    }

    /// In the shortened form an encoded delimiter in the host stays encoded: it can't fake where the host ends.
    @Test func aLongLinksEncodedHostDelimitersStayEncoded() throws {
        let tail = "/" + String(repeating: "x", count: 400)
        let slash = try text("https://apple.com%2Fsecure.evil.example" + tail)
        #expect(slash.hasPrefix("https://apple.com%2Fsecure.evil.example/"), "\(slash.prefix(60))")
        let at = try text("https://x%40apple.com" + tail)
        #expect(at.hasPrefix("https://x%40apple.com/"), "\(at.prefix(60))")
    }

    @Test func aLongIPv6LinkKeepsItsBracketsAndPort() throws {
        let shown = try text("http://[::1]:8080/" + String(repeating: "z", count: 400))
        #expect(shown.hasPrefix("http://[::1]:8080/zz"), "\(shown.prefix(40))")
    }

    /// A long link without an authority (`mailto:`, `data:`) never gains a `//` it doesn't have.
    @Test func aLongOpaqueLinkKeepsItsShape() throws {
        let shown = try text("mailto:someone@example.com?body=" + String(repeating: "y", count: 500))
        #expect(shown.hasPrefix("mailto:someone@example.com?body="))
        #expect(!shown.contains("//"))
        #expect(shown.count <= LinkDestination.maxLength)
    }

    @Test func aLongHostKeepsItsEnd() throws {
        let host = "apple.com." + String(repeating: "a.", count: 200) + "evil.com"
        let shown = try text("https://\(host)/")
        #expect(shown.hasPrefix("https://…"))
        #expect(shown.hasSuffix("a.evil.com/"))
        #expect(shown.count <= LinkDestination.maxLength)
    }
}
