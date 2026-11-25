import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct PairingLinkTests {
    static let key = Data(repeating: 7, count: 32)
    static let token = Data(0..<16)
    static func link(
        scheme: String = "percolator", urls: [String] = ["ws://192.168.1.5:7777"], name: String? = "Hugo's Mac"
    ) -> PairingLink {
        PairingLink(scheme: scheme, hostKey: key, token: token, expiresAt: Date(timeIntervalSince1970: 1_800_000_300), hostName: name, urls: urls)
    }

    @Test func roundTrips() throws {
        let original = Self.link(urls: ["ws://192.168.1.5:7777", "ws://[fd00::1]:7777", "wss://mac.example.com"])
        let text = try original.formatted()
        #expect(text.hasPrefix("percolator://pair?v=1&k="))
        #expect(try PairingLink.parse(text) == original)
    }

    @Test func debugSchemeRoundTripsAndIsAccepted() throws {
        let text = try Self.link(scheme: "percolator-dev").formatted()
        #expect(text.hasPrefix("percolator-dev://pair?"))
        #expect(try PairingLink.parse(text).scheme == "percolator-dev")
    }

    @Test func urlsArePercentEncodedAndAmpersandsInNamesSurvive() throws {
        let text = try Self.link(name: "A&B=C #1").formatted()
        #expect(!text.contains("ws://"))
        #expect(try PairingLink.parse(text).hostName == "A&B=C #1")
    }

    @Test func isShortEnoughForAQRCode() throws {
        #expect(try Self.link(urls: Array(repeating: "ws://192.168.100.200:7777", count: 4)).formatted().utf8.count < 450)
    }

    @Test func unknownParametersAreIgnoredAndOrderDoesNotMatter() throws {
        let text = try Self.link().formatted() + "&zz=1&future=%20"
        #expect(try PairingLink.parse(text) == Self.link())
    }

    @Test func missingNameParses() throws {
        let text = try Self.link(name: nil).formatted()
        #expect(try PairingLink.parse(text).hostName == nil)
    }

    @Test func rejectsHostileOrInvalidLinks() throws {
        let good = try Self.link().formatted()
        let fails = Self.fails
        fails("https://pair?v=1", .notAPairingLink)
        fails("percolator://other?v=1", .notAPairingLink)
        fails("garbage", .notAPairingLink)
        fails(String(repeating: "a", count: 5000), .notAPairingLink)
        fails(good.replacingOccurrences(of: "v=1", with: "v=2"), .unsupportedVersion)
        fails(good.replacingOccurrences(of: "&k=", with: "&kk="), .invalidHostKey)                  // missing k
        fails(good.replacingOccurrences(of: Self.key.base64URL, with: Data(repeating: 7, count: 31).base64URL), .invalidHostKey)
        fails(good.replacingOccurrences(of: Self.token.base64URL, with: Data(repeating: 1, count: 15).base64URL), .invalidToken)
        fails(good.replacingOccurrences(of: "x=1800000300", with: "x=soon"), .invalidExpiry)
        fails(good.replacingOccurrences(of: "&u=ws%3A%2F%2F192.168.1.5%3A7777", with: ""), .noRoutes)
        fails(good + String(repeating: "&u=ws%3A%2F%2F10.0.0.1%3A1", count: 8), .tooManyRoutes)
        #expect(try PairingLink.parse(good + (2...8).map { "&u=ws%3A%2F%2F10.0.0.\($0)%3A1" }.joined()).urls.count == 8)
        fails(good.replacingOccurrences(of: "ws%3A", with: "http%3A"), .invalidRoute)
        fails(good.replacingOccurrences(of: "ws%3A%2F%2F192.168.1.5%3A7777", with: "ws%3A%2F%2Fuser%3Apw%40host%3A1"), .invalidRoute)
        fails(good.replacingOccurrences(of: "ws%3A%2F%2F192.168.1.5%3A7777", with: "ws%3A%2F%2F"), .invalidRoute)
        let longName = String(repeating: "n", count: 101)
        let withLongName = "percolator://pair?v=1&k=\(Self.key.base64URL)&t=\(Self.token.base64URL)&x=1800000300&n=\(longName)&u=ws%3A%2F%2Fa%3A1"
        fails(withLongName, .nameTooLong)
    }

    @Test func currentSchemeFollowsTheBuild() {
        #expect(PairingLink.currentScheme == (PercolatorHome.isDebugBuild ? "percolator-dev" : "percolator"))
    }

    static func fails(_ text: String, _ failure: PairingLink.Failure) {
        do {
            _ = try PairingLink.parse(text)
            Issue.record("parsed \(text)")
        } catch {
            #expect(error == failure, "\(text)")
        }
    }

    static func raw(
        v: String = "v=1", k: String? = nil, t: String? = nil, x: String = "x=1800000300", extra: [String] = [],
        routes: [String] = ["u=ws%3A%2F%2Fa%3A1"], scheme: String = "percolator", host: String = "pair"
    ) -> String {
        let parts = [v, "k=\(k ?? key.base64URL)", "t=\(t ?? token.base64URL)", x] + extra + routes
        return "\(scheme)://\(host)?" + parts.joined(separator: "&")
    }

    @Test func badExpiryIsRejected() {
        for x in ["x=99999999999999999999", "x=-5", "x=", "x=1.5"] { Self.fails(Self.raw(x: x), .invalidExpiry) }
    }

    @Test func firstValueWinsForSingleParametersAndRoutesKeepOrder() throws {
        let link = try PairingLink.parse(Self.raw(extra: ["k=bad", "t=bad", "v=2", "x=1", "n=First", "n=Second"],
                                                  routes: ["u=ws%3A%2F%2Fa%3A1", "u=wss%3A%2F%2Fb%3A2"]))
        #expect(link.hostKey == Self.key)
        #expect(link.token == Self.token)
        #expect(link.expiresAt == Date(timeIntervalSince1970: 1_800_000_300))
        #expect(link.hostName == "First")
        #expect(link.urls == ["ws://a:1", "wss://b:2"])
    }

    @Test func badPercentEncodingSkipsThePair() throws {
        Self.fails(Self.raw(k: "%ZZ"), .invalidHostKey)
        Self.fails(Self.raw(t: "%FF"), .invalidToken)
        Self.fails(Self.raw(x: "x=%FF"), .invalidExpiry)
        Self.fails(Self.raw(v: "v=%ZZ"), .unsupportedVersion)
        #expect(try PairingLink.parse(Self.raw(extra: ["n=%FF"])).hostName == nil)
        #expect(try PairingLink.parse(Self.raw(extra: ["u"])).urls == ["ws://a:1"])
        // A malformed escape isn't dropped (URLComponents keeps the `%` literally), but it is never a valid route.
        Self.fails(Self.raw(routes: ["u=ws%3A%2F%2Fa%3A1", "u=%ZZ"]), .invalidRoute)
        #expect(try PairingLink.parse(Self.raw(routes: ["u=ws%3A%2F%2Fa%3A1", "u=%FF"])).urls == ["ws://a:1"])
        Self.fails(Self.raw(routes: ["u="]), .invalidRoute)
        Self.fails(Self.raw(routes: []), .noRoutes)
    }

    @Test func emptyOrControlOnlyNameIsNilAndNamesAreCleaned() throws {
        #expect(try PairingLink.parse(Self.raw(extra: ["n="])).hostName == nil)
        #expect(try PairingLink.parse(Self.raw(extra: ["n=%0A%07"])).hostName == nil)
        let cleaned = try PairingLink.parse(Self.raw(extra: ["n=Mac%E2%80%AEevil%0Aname%C2%85"])).hostName
        #expect(cleaned == "Macevilname")
        // Line separator, zero-width space, tag character (#533).
        let invisible = try PairingLink.parse(Self.raw(extra: ["n=Mac%E2%80%A8%E2%80%8Bbook%F3%A0%81%81"])).hostName
        #expect(invisible == "Macbook")
    }

    @Test func schemeAndHostAreCaseInsensitive() throws {
        let link = try PairingLink.parse(Self.raw(scheme: "PERCOLATOR", host: "PAIR"))
        #expect(link.scheme == "percolator")
    }

    @Test func routesWithQueryFragmentPortOrLengthAreRejected() {
        func route(_ r: String) -> String {
            Self.raw(routes: ["u=" + r.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!])
        }
        Self.fails(route("ws://a:1?x=1"), .invalidRoute)
        Self.fails(route("ws://a:1#frag"), .invalidRoute)
        Self.fails(route("ws://a:0"), .invalidRoute)
        Self.fails(route("ws://a:65536"), .invalidRoute)
        Self.fails(route("ws://a:99999999"), .invalidRoute)
        Self.fails(route("ws://" + String(repeating: "a", count: 252)), .invalidRoute)  // 257 bytes
        #expect(throws: Never.self) { _ = try PairingLink.parse(route("ws://a:65535")) }
        #expect(throws: Never.self) { _ = try PairingLink.parse(route("ws://" + String(repeating: "a", count: 251))) } // 256
    }

    @Test func totalLengthBoundaryIs2048() throws {
        let base = Self.raw()
        func padded(to length: Int) -> String { base + "&z=" + String(repeating: "a", count: length - base.utf8.count - 3) }
        #expect(padded(to: 2048).utf8.count == 2048)
        #expect(try PairingLink.parse(padded(to: 2048)) == Self.link(urls: ["ws://a:1"], name: nil))
        Self.fails(padded(to: 2049), .notAPairingLink)
    }

    @Test func formattingRejectsBadExpiry() {
        for seconds in [Double.nan, .infinity, -.infinity, -1, 1e300, 1e16] {
            var link = Self.link()
            link.expiresAt = Date(timeIntervalSince1970: seconds)
            #expect(throws: PairingLink.Failure.invalidExpiry, "\(seconds)") { _ = try link.formatted() }
        }
    }

    @Test func formattingRejectsLinksThatWouldBeTooLongToParse() {
        let name = String(repeating: "😀", count: 100)
        let urls = Array(repeating: "ws://" + String(repeating: "h", count: 240), count: 4)
        #expect(throws: PairingLink.Failure.tooLong) { _ = try Self.link(urls: urls, name: name).formatted() }
    }

    @Test func formattingValidatesToo() {
        #expect(throws: PairingLink.Failure.invalidHostKey) {
            _ = try PairingLink(scheme: "percolator", hostKey: Data(count: 31), token: Self.token, expiresAt: .now, hostName: nil, urls: ["ws://a:1"]).formatted()
        }
        #expect(throws: PairingLink.Failure.noRoutes) { _ = try Self.link(urls: []).formatted() }
        #expect(throws: PairingLink.Failure.tooManyRoutes) { _ = try Self.link(urls: Array(repeating: "ws://a:1", count: 9)).formatted() }
        #expect(throws: PairingLink.Failure.invalidRoute) { _ = try Self.link(urls: ["ftp://a:1"]).formatted() }
        #expect(throws: PairingLink.Failure.nameTooLong) { _ = try Self.link(name: String(repeating: "n", count: 101)).formatted() }
    }
}
