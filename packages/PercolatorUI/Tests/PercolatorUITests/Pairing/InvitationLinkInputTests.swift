import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// What a pairing link field or a scanned code shows before anything connects (`InvitationLinkInput`), shared by the
/// Mac's Add Host and the iOS pairing sheet.
@Suite(.timeLimit(.minutes(1))) struct InvitationLinkInputTests {
    typealias Link = PairingLink

    static let key = Data([0x3f, 0x9a, 0x71, 0xc0] + Array(repeating: 0x55, count: 26) + [0xd2, 0xe1])
    static let token = Data(repeating: 0x07, count: InvitationProofs.tokenLength)
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    static func link(
        scheme: String = Link.debugScheme, expiresAt: Date = now + 300, hostName: String? = "Studio",
        urls: [String] = ["ws://studio.local:7420", "ws://100.64.0.2:7420"]
    ) -> Link {
        Link(scheme: scheme, hostKey: key, token: token, expiresAt: expiresAt, hostName: hostName, urls: urls)
    }

    static func evaluate(_ text: String, scheme: String = Link.debugScheme) -> InvitationLinkInput {
        InvitationLinkInput.evaluate(text, now: now, scheme: scheme)
    }

    @Test func aLinkPreviewsItsHostAddressesAndKey() throws {
        let preview = try #require(Self.evaluate(try Self.link().formatted()).preview)
        #expect(preview.defaultName == "Studio")
        #expect(preview.routeCount == 2)
        #expect(preview.addresses == "2 addresses")
        #expect(preview.fingerprint == "3f9a 71c0 … d2e1")
        #expect(preview.routes.map(\.absoluteString) == ["ws://studio.local:7420", "ws://100.64.0.2:7420"])
        #expect(!preview.looksExpired)
        #expect(preview.identity == Self.key + Self.token)
    }

    @Test func aLinkWithoutANameIsNamedAfterItsFirstAddress() throws {
        let text = try Self.link(hostName: nil, urls: ["wss://mini.example.com/percolator"]).formatted()
        let preview = try #require(Self.evaluate(text).preview)
        #expect(preview.defaultName == "mini.example.com")
        #expect(preview.addresses == "1 address")
    }

    @Test func anExpiredLinkStillPreviews() throws {
        let preview = try #require(Self.evaluate(try Self.link(expiresAt: Self.now - 1).formatted()).preview)
        #expect(preview.looksExpired)
    }

    @Test func surroundingWhitespaceIsIgnored() throws {
        #expect(Self.evaluate("  \(try Self.link().formatted())\n").preview != nil)
        #expect(Self.evaluate("  \n") == .empty)
    }

    @Test func aLinkForTheOtherBuildIsRefused() throws {
        let release = try Self.link(scheme: Link.releaseScheme).formatted()
        #expect(Self.evaluate(release, scheme: Link.debugScheme) == .invalid(InvitationLinkInput.wrongBuild(link: Link.releaseScheme)))
        let debug = try Self.link(scheme: Link.debugScheme).formatted()
        #expect(Self.evaluate(debug, scheme: Link.releaseScheme) == .invalid(InvitationLinkInput.wrongBuild(link: Link.debugScheme)))
        #expect(InvitationLinkInput.wrongBuild(link: Link.debugScheme).contains("Percolator Dev"))
        #expect(Self.evaluate(release, scheme: Link.releaseScheme).preview != nil)
    }

    struct Malformed: Sendable, CustomTestStringConvertible {
        let text: String
        let failure: Link.Failure
        var testDescription: String { text }
    }

    static let malformed: [Malformed] = [
        Malformed(text: "https://example.com", failure: .notAPairingLink),
        Malformed(text: "percolator-dev://pair", failure: .notAPairingLink),
        Malformed(text: "percolator-dev://pair?v=2&k=a", failure: .unsupportedVersion),
        Malformed(text: "percolator-dev://pair?v=1&k=short", failure: .invalidHostKey),
    ]

    @Test(arguments: malformed)
    func aMalformedLinkSaysWhy(_ c: Malformed) {
        #expect(Self.evaluate(c.text) == .invalid(InvitationLinkInput.message(for: c.failure, scheme: Link.debugScheme)))
    }

    @Test func everyParseFailureHasItsOwnCopy() {
        let failures: [Link.Failure] = [
            .notAPairingLink, .unsupportedVersion, .invalidHostKey, .invalidToken, .invalidExpiry, .noRoutes,
            .tooManyRoutes, .invalidRoute, .nameTooLong, .tooLong,
        ]
        let messages = Set(failures.map { InvitationLinkInput.message(for: $0) })
        #expect(messages.count == failures.count)
        #expect(InvitationLinkInput.message(for: .unsupportedVersion).contains("needs a newer Percolator"))
        #expect(!InvitationLinkInput.message(for: .unsupportedVersion).contains("Mac"), "read on an iPhone too")
        #expect(InvitationLinkInput.message(for: .notAPairingLink, scheme: "percolator").contains("percolator://pair"))
    }

    @Test func routeLabelsNameHostAndPort() throws {
        let urls = try ["ws://studio.local:7420", "wss://mini.example.com"].map { try #require(URL(string: $0)) }
        #expect(urls.map(InvitationPreview.routeLabel) == ["studio.local:7420", "mini.example.com"])
        #expect(InvitationPreview.routeList(urls) == "studio.local:7420 and mini.example.com")
    }
}
